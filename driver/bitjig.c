// SPDX-License-Identifier: GPL-2.0-or-later
/*
 * bitjig USB hardware debugger
 *
 * Gives programs /dev/bitjigN for raw commands, and gives the rest of Linux a normal I2C bus and serial port. Everything goes
 * through one command at a time, so all three can be used together.
 *
 * While anything is open, the driver sends a command every second. The device turns itself off if that stops for 3 seconds.
 */
#include <linux/delay.h>
#include <linux/i2c.h>
#include <linux/idr.h>
#include <linux/kfifo.h>
#include <linux/kref.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/slab.h>
#include <linux/tty.h>
#include <linux/tty_driver.h>
#include <linux/tty_flip.h>
#include <linux/uaccess.h>
#include <linux/version.h>
#if LINUX_VERSION_CODE >= KERNEL_VERSION(6, 12, 0)
#include <linux/unaligned.h>
#else
#include <asm/unaligned.h>
#endif
#include <linux/usb.h>
#include <linux/workqueue.h>
#include "bitjig.h"

#define OP_REG_READ	0x01
#define OP_REG_WRITE	0x02
#define OP_UART_TX	0x10
#define OP_UART_RX	0x11
#define OP_I2C		0x20

#define REG_ID		0x00
#define REG_VERSION	0x04
#define REG_CLOCK	0x08
#define REG_STATUS	0x10
#define REG_POWER	0x20
#define  POWER_CONVERTERS 0x05
#define  POWER_SWITCHES	0x0A
#define REG_MODE	0x24
#define REG_UART_CFG	0x40
#define REG_UART_LEVEL	0x44
#define REG_LA_CTRL	0x60

#define ID_V1		0xB17A0001
#define HEADER		8
#define RX_SIZE		33280		/* the longest reply, rounded up to whole packets */
#define TIMEOUT_MS	4000
#define UART_ROOM	2047
#define I2C_STEPS	64		/* per command: under 3 s even at the slowest bit rate */
#define MAX_DEVICES	16

struct bitjig {
	struct kref kref;
	struct usb_device *udev;
	struct usb_interface *intf;
	unsigned int in, out;

	struct mutex lock;		/* one command at a time, and the fields below */
	bool gone, broken;
	int users;
	u8 *tx, *rx;
	u32 clock, version;

	struct delayed_work alive;
	struct i2c_adapter i2c;

	struct tty_port port;
	int line;
	struct delayed_work uart;
	struct kfifo uart_tx;
	spinlock_t uart_lock;		/* uart_tx */
	bool uart_open;
	u32 uart_cfg;
};

static struct usb_driver bitjig_driver;
static struct tty_driver *bitjig_tty;
static struct bitjig *bitjig_lines[MAX_DEVICES];
static DEFINE_MUTEX(bitjig_lines_lock);

static void bitjig_free(struct kref *kref)
{
	struct bitjig *bj = container_of(kref, struct bitjig, kref);

	kfifo_free(&bj->uart_tx);
	kfree(bj->tx);
	kfree(bj->rx);
	usb_put_intf(bj->intf);
	usb_put_dev(bj->udev);
	kfree(bj);
}

/* ------------------------------------------------------------------ commands */

/*
 * Sends the payload already in bj->tx + HEADER and leaves the reply in bj->rx + HEADER. Called with bj->lock held.
 * Returns the reply length or a negative error. *status is only set when a reply arrived.
 *
 * The device can hold a whole reply to any command that has a payload, so sending everything first cannot lock up.
 */
static int bitjig_cmd(struct bitjig *bj, u8 op, u32 arg, u16 len, u8 *status)
{
	int ret, got;

	lockdep_assert_held(&bj->lock);
	if (bj->gone)
		return -ENODEV;
	if (bj->broken)
		return -EIO;

	bj->tx[0] = 0xB7;
	bj->tx[1] = op;
	put_unaligned_le16(len, bj->tx + 2);
	put_unaligned_le32(arg, bj->tx + 4);
	ret = usb_bulk_msg(bj->udev, bj->out, bj->tx, HEADER + len, &got, TIMEOUT_MS);
	if (!ret && got != HEADER + len)
		ret = -EIO;
	if (!ret)
		ret = usb_bulk_msg(bj->udev, bj->in, bj->rx, RX_SIZE, &got, TIMEOUT_MS);
	if (!ret && (got < HEADER || bj->rx[0] != 0x7B || bj->rx[1] != op || got != HEADER + get_unaligned_le16(bj->rx + 2)))
		ret = -EPROTO;
	if (ret) {
		/* The device and the driver may disagree about where a command starts. A reset is the only way back. */
		if (ret != -ENODEV && ret != -ESHUTDOWN) {
			dev_warn(&bj->intf->dev, "command %02x failed (%d)\n", op, ret);
			bj->broken = true;
			if (usb_get_intfdata(bj->intf))		/* bitjig_probe does its own */
				usb_queue_reset_device(bj->intf);
		}
		return ret;
	}
	*status = bj->rx[4];
	return got - HEADER;
}

static int bitjig_status_errno(u8 status)
{
	switch (status) {
	case 0: return 0;
	case 1: return -EOPNOTSUPP;
	case 2: return -EINVAL;
	case 3: return -ENOSPC;
	case 4: return -ESHUTDOWN;	/* switched off for safety */
	default: return -EPROTO;
	}
}

static int bitjig_read_reg(struct bitjig *bj, u32 reg, u32 *value)
{
	u8 status;
	int ret = bitjig_cmd(bj, OP_REG_READ, reg, 0, &status);

	if (ret < 0)
		return ret;
	if (status)
		return bitjig_status_errno(status);
	if (ret != 4)
		return -EPROTO;
	*value = get_unaligned_le32(bj->rx + HEADER);
	return 0;
}

static int bitjig_write_reg(struct bitjig *bj, u32 reg, u32 value)
{
	u8 status;
	int ret;

	put_unaligned_le32(value, bj->tx + HEADER);
	ret = bitjig_cmd(bj, OP_REG_WRITE, reg, 4, &status);
	return ret < 0 ? ret : bitjig_status_errno(status);
}

/* ------------------------------------------------------------------ users and safety */

static void bitjig_alive(struct work_struct *work)
{
	struct bitjig *bj = container_of(work, struct bitjig, alive.work);
	u32 status;

	mutex_lock(&bj->lock);
	if (bj->users && !bj->gone) {
		if (!bj->broken) {
			bitjig_read_reg(bj, REG_STATUS, &status);
			/* the device forgets its settings when it turns itself off */
			if (bj->uart_open)
				bitjig_write_reg(bj, REG_UART_CFG, bj->uart_cfg);
		}
		schedule_delayed_work(&bj->alive, HZ);
	}
	mutex_unlock(&bj->lock);
}

static void bitjig_safe(struct bitjig *bj)
{
	u32 power;

	if (bj->gone || bj->broken || bitjig_read_reg(bj, REG_POWER, &power))
		return;
	bitjig_write_reg(bj, REG_MODE, 0);
	bitjig_write_reg(bj, REG_LA_CTRL, 2);
	if (power & POWER_SWITCHES) {
		/* with its converter still on, an open switch drains what is left on the port */
		bitjig_write_reg(bj, REG_POWER, power & POWER_CONVERTERS);
		msleep(50);
	}
	bitjig_write_reg(bj, REG_POWER, 0);
}

static int bitjig_get(struct bitjig *bj)
{
	int ret = 0;

	mutex_lock(&bj->lock);
	if (bj->gone)
		ret = -ENODEV;
	else if (bj->users++ == 0)
		schedule_delayed_work(&bj->alive, 0);
	mutex_unlock(&bj->lock);
	return ret;
}

static void bitjig_put(struct bitjig *bj)
{
	mutex_lock(&bj->lock);
	if (--bj->users == 0)
		bitjig_safe(bj);
	mutex_unlock(&bj->lock);
}

/* ------------------------------------------------------------------ /dev/bitjigN */

static int bitjig_open(struct inode *inode, struct file *file)
{
	struct usb_interface *intf = usb_find_interface(&bitjig_driver, iminor(inode));
	struct bitjig *bj = intf ? usb_get_intfdata(intf) : NULL;
	int ret;

	if (!bj)
		return -ENODEV;
	ret = bitjig_get(bj);
	if (ret)
		return ret;
	kref_get(&bj->kref);
	file->private_data = bj;
	return nonseekable_open(inode, file);
}

static int bitjig_release(struct inode *inode, struct file *file)
{
	struct bitjig *bj = file->private_data;

	bitjig_put(bj);
	kref_put(&bj->kref, bitjig_free);
	return 0;
}

static long bitjig_xfer(struct bitjig *bj, void __user *user)
{
	struct bitjig_xfer x;
	long ret;

	if (copy_from_user(&x, user, sizeof(x)))
		return -EFAULT;
	if (x.tx_len > BITJIG_MAX_TX || x.reserved)
		return -EINVAL;
	if (mutex_lock_interruptible(&bj->lock))
		return -ERESTARTSYS;
	ret = -EFAULT;
	if (copy_from_user(bj->tx + HEADER, u64_to_user_ptr(x.tx), x.tx_len))
		goto out;
	ret = bitjig_cmd(bj, x.op, x.arg, x.tx_len, &x.status);
	if (ret < 0)
		goto out;
	if (ret > x.rx_len) {
		ret = -EMSGSIZE;
		goto out;
	}
	x.rx_len = ret;
	ret = 0;
	if (copy_to_user(u64_to_user_ptr(x.rx), bj->rx + HEADER, x.rx_len) || copy_to_user(user, &x, sizeof(x)))
		ret = -EFAULT;
out:
	mutex_unlock(&bj->lock);
	return ret;
}

static long bitjig_ioctl(struct file *file, unsigned int cmd, unsigned long arg)
{
	struct bitjig *bj = file->private_data;

	switch (cmd) {
	case BITJIG_XFER:
		return bitjig_xfer(bj, (void __user *)arg);
	case BITJIG_INFO: {
		struct bitjig_info info = { .i2c_bus = bj->i2c.nr, .tty = bj->line, .version = bj->version };

		return copy_to_user((void __user *)arg, &info, sizeof(info)) ? -EFAULT : 0;
	}
	default:
		return -ENOTTY;
	}
}

static const struct file_operations bitjig_fops = {
	.owner = THIS_MODULE,
	.open = bitjig_open,
	.release = bitjig_release,
	.unlocked_ioctl = bitjig_ioctl,
	.compat_ioctl = compat_ptr_ioctl,
};

static struct usb_class_driver bitjig_class = {
	.name = "bitjig%d",
	.fops = &bitjig_fops,
	.minor_base = 240,
};

/* ------------------------------------------------------------------ I2C */

enum { STEP_START, STEP_STOP, STEP_WRITE, STEP_READ };

struct bitjig_i2c {
	struct bitjig *bj;
	int n;				/* steps waiting */
	u8 *into[I2C_STEPS];		/* where each step's reply byte goes */
	bool address[I2C_STEPS];
};

static int bitjig_i2c_run(struct bitjig_i2c *q)
{
	struct bitjig *bj = q->bj;
	u8 status, *reply = bj->rx + HEADER;
	int i, n = q->n, ret;

	q->n = 0;
	if (!n)
		return 0;
	ret = bitjig_cmd(bj, OP_I2C, 0, 2 * n, &status);
	if (ret < 0)
		return ret;
	if (status)
		return bitjig_status_errno(status);
	if (ret != n + 1)
		return -EPROTO;
	switch (reply[n]) {
	case 0:
		break;
	case 1:
		return -ETIMEDOUT;
	case 2:
		return -EAGAIN;
	default:
		for (i = 0; i < n; i++)
			if (q->address[i] && reply[i] == 1)
				return -ENXIO;	/* nothing at that address */
		return -EIO;			/* data was refused */
	}
	for (i = 0; i < n; i++)
		if (q->into[i])
			*q->into[i] = reply[i];
	return 0;
}

static int bitjig_i2c_step(struct bitjig_i2c *q, u8 step, u8 data, u8 *into, bool address)
{
	q->bj->tx[HEADER + 2 * q->n] = step;
	q->bj->tx[HEADER + 2 * q->n + 1] = data;
	q->into[q->n] = into;
	q->address[q->n] = address;
	return ++q->n == I2C_STEPS ? bitjig_i2c_run(q) : 0;
}

static int bitjig_i2c_xfer(struct i2c_adapter *adap, struct i2c_msg *msgs, int num)
{
	struct bitjig *bj = i2c_get_adapdata(adap);
	struct bitjig_i2c *q = kzalloc(sizeof(*q), GFP_KERNEL);
	int i, j, stop, ret = 0;

	if (!q)
		return -ENOMEM;
	q->bj = bj;
	mutex_lock(&bj->lock);
	for (i = 0; i < num && !ret; i++) {
		struct i2c_msg *m = &msgs[i];
		bool read = m->flags & I2C_M_RD;

		ret = bitjig_i2c_step(q, STEP_START, 0, NULL, false);
		if (!ret)
			ret = bitjig_i2c_step(q, STEP_WRITE, i2c_8bit_addr_from_msg(m), NULL, true);
		for (j = 0; j < m->len && !ret; j++)
			ret = read ? bitjig_i2c_step(q, STEP_READ, j == m->len - 1, &m->buf[j], false)
				   : bitjig_i2c_step(q, STEP_WRITE, m->buf[j], NULL, false);
	}
	if (ret)
		q->n = 0;
	/* always finish with a stop, so that a failed transfer lets go of the bus */
	stop = bitjig_i2c_step(q, STEP_STOP, 0, NULL, false);
	if (!stop)
		stop = bitjig_i2c_run(q);
	mutex_unlock(&bj->lock);
	kfree(q);
	return ret ? ret : stop ? stop : num;
}

static u32 bitjig_i2c_func(struct i2c_adapter *adap)
{
	return I2C_FUNC_I2C | I2C_FUNC_SMBUS_EMUL;
}

static const struct i2c_algorithm bitjig_i2c_algo = {
	.master_xfer = bitjig_i2c_xfer,
	.functionality = bitjig_i2c_func,
};

/* ------------------------------------------------------------------ serial port */

/* Moves bytes both ways. Runs all the time the port is open, because the device cannot start a transfer itself. */
static void bitjig_uart_work(struct work_struct *work)
{
	struct bitjig *bj = container_of(work, struct bitjig, uart.work);
	unsigned int waiting, room, n;
	unsigned long flags;
	bool busy = false;
	u32 level;
	u8 status;
	int ret;

	mutex_lock(&bj->lock);
	if (bj->gone || !bj->uart_open) {
		mutex_unlock(&bj->lock);
		return;
	}
	if (bj->broken || bitjig_read_reg(bj, REG_UART_LEVEL, &level))
		goto out;
	waiting = level & 0xFFFF;
	room = UART_ROOM - min_t(u32, level >> 16, UART_ROOM);

	waiting = min(waiting, tty_buffer_space_avail(&bj->port));
	if (waiting) {
		ret = bitjig_cmd(bj, OP_UART_RX, min(waiting, 1024U), 0, &status);
		if (ret > 0 && !status) {
			tty_insert_flip_string(&bj->port, bj->rx + HEADER, ret);
			tty_flip_buffer_push(&bj->port);
			busy = true;
		}
	}
	spin_lock_irqsave(&bj->uart_lock, flags);
	n = kfifo_out_peek(&bj->uart_tx, bj->tx + HEADER, min(room, (unsigned int)BITJIG_MAX_TX));
	spin_unlock_irqrestore(&bj->uart_lock, flags);
	if (n) {
		ret = bitjig_cmd(bj, OP_UART_TX, 0, n, &status);
		if (ret >= 0 && status != 3) {	/* if there was no room, try again later */
			spin_lock_irqsave(&bj->uart_lock, flags);
			/* the queue may have been flushed meanwhile */
			n = min(n, kfifo_len(&bj->uart_tx));
			while (n--)
				kfifo_skip(&bj->uart_tx);
			spin_unlock_irqrestore(&bj->uart_lock, flags);
			tty_port_tty_wakeup(&bj->port);
			busy = true;
		}
	}
out:
	mutex_unlock(&bj->lock);
	schedule_delayed_work(&bj->uart, busy ? 0 : msecs_to_jiffies(4));
}

static int bitjig_uart_activate(struct tty_port *port, struct tty_struct *tty)
{
	struct bitjig *bj = container_of(port, struct bitjig, port);
	int ret = bitjig_get(bj);

	if (ret)
		return ret;
	mutex_lock(&bj->lock);
	bj->uart_open = true;
	mutex_unlock(&bj->lock);
	schedule_delayed_work(&bj->uart, 0);
	return 0;
}

static void bitjig_uart_shutdown(struct tty_port *port)
{
	struct bitjig *bj = container_of(port, struct bitjig, port);

	mutex_lock(&bj->lock);
	bj->uart_open = false;
	mutex_unlock(&bj->lock);
	cancel_delayed_work_sync(&bj->uart);
	kfifo_reset(&bj->uart_tx);
	bitjig_put(bj);
}

static void bitjig_uart_destruct(struct tty_port *port)
{
	struct bitjig *bj = container_of(port, struct bitjig, port);

	kref_put(&bj->kref, bitjig_free);
}

static const struct tty_port_operations bitjig_port_ops = {
	.activate = bitjig_uart_activate,
	.shutdown = bitjig_uart_shutdown,
	.destruct = bitjig_uart_destruct,
};

static void bitjig_uart_set_termios(struct tty_struct *tty, const struct ktermios *old)
{
	struct bitjig *bj = tty->driver_data;
	struct ktermios *t = &tty->termios;
	speed_t baud = tty_get_baud_rate(tty);
	u32 div, cfg;

	mutex_lock(&bj->lock);
	if (!baud)
		baud = 115200;
	div = clamp_t(u32, DIV_ROUND_CLOSEST(bj->clock, baud), 8, 65536);
	baud = DIV_ROUND_CLOSEST(bj->clock, div);
	cfg = div - 1;
	if (t->c_cflag & PARENB)
		cfg |= 1 << 16;
	if (t->c_cflag & PARODD)
		cfg |= 1 << 17;
	if (t->c_cflag & CSTOPB)
		cfg |= 1 << 18;
	/* 8 data bits only, no modem lines */
	t->c_cflag &= ~(CSIZE | CMSPAR | CRTSCTS);
	t->c_cflag |= CS8;
	bj->uart_cfg = cfg;
	bitjig_write_reg(bj, REG_UART_CFG, cfg);
	mutex_unlock(&bj->lock);
	tty_encode_baud_rate(tty, baud, baud);
}

static int bitjig_tty_install(struct tty_driver *driver, struct tty_struct *tty)
{
	struct bitjig *bj;
	int ret;

	mutex_lock(&bitjig_lines_lock);
	bj = bitjig_lines[tty->index];
	if (bj)
		tty_port_get(&bj->port);	/* until bitjig_tty_cleanup */
	mutex_unlock(&bitjig_lines_lock);
	if (!bj)
		return -ENODEV;
	tty->driver_data = bj;
	ret = tty_port_install(&bj->port, driver, tty);
	if (ret)
		tty_port_put(&bj->port);
	return ret;
}

static void bitjig_tty_cleanup(struct tty_struct *tty)
{
	struct bitjig *bj = tty->driver_data;

	tty->driver_data = NULL;
	tty_port_put(&bj->port);
}

static int bitjig_tty_open(struct tty_struct *tty, struct file *file)
{
	struct bitjig *bj = tty->driver_data;
	int ret = tty_port_open(&bj->port, tty, file);

	if (!ret)
		bitjig_uart_set_termios(tty, NULL);
	return ret;
}

static void bitjig_tty_close(struct tty_struct *tty, struct file *file)
{
	struct bitjig *bj = tty->driver_data;

	if (bj)
		tty_port_close(&bj->port, tty, file);
}

static void bitjig_tty_hangup(struct tty_struct *tty)
{
	struct bitjig *bj = tty->driver_data;

	tty_port_hangup(&bj->port);
}

static ssize_t bitjig_tty_write(struct tty_struct *tty, const u8 *buf, size_t count)
{
	struct bitjig *bj = tty->driver_data;

	count = kfifo_in_spinlocked(&bj->uart_tx, buf, count, &bj->uart_lock);
	if (count)
		mod_delayed_work(system_wq, &bj->uart, 0);
	return count;
}

static unsigned int bitjig_tty_write_room(struct tty_struct *tty)
{
	struct bitjig *bj = tty->driver_data;

	return kfifo_avail(&bj->uart_tx);
}

static unsigned int bitjig_tty_chars(struct tty_struct *tty)
{
	struct bitjig *bj = tty->driver_data;

	return kfifo_len(&bj->uart_tx);
}

static void bitjig_tty_flush(struct tty_struct *tty)
{
	struct bitjig *bj = tty->driver_data;
	unsigned long flags;

	spin_lock_irqsave(&bj->uart_lock, flags);
	kfifo_reset(&bj->uart_tx);
	spin_unlock_irqrestore(&bj->uart_lock, flags);
	tty_wakeup(tty);
}

static const struct tty_operations bitjig_tty_ops = {
	.install = bitjig_tty_install,
	.cleanup = bitjig_tty_cleanup,
	.open = bitjig_tty_open,
	.close = bitjig_tty_close,
	.hangup = bitjig_tty_hangup,
	.write = bitjig_tty_write,
	.write_room = bitjig_tty_write_room,
	.chars_in_buffer = bitjig_tty_chars,
	.flush_buffer = bitjig_tty_flush,
	.set_termios = bitjig_uart_set_termios,
};

/* ------------------------------------------------------------------ USB */

static int bitjig_probe(struct usb_interface *intf, const struct usb_device_id *id)
{
	struct usb_device *udev = interface_to_usbdev(intf);
	struct usb_endpoint_descriptor *in, *out;
	struct device *ttydev;
	struct bitjig *bj;
	u32 value = 0;
	int ret;

	if (udev->speed < USB_SPEED_HIGH) {
		dev_err(&intf->dev, "needs a USB 2.0 High Speed port or hub\n");
		return -ENODEV;
	}
	ret = usb_find_common_endpoints(intf->cur_altsetting, &in, &out, NULL, NULL);
	if (ret)
		return ret;

	bj = kzalloc(sizeof(*bj), GFP_KERNEL);
	if (!bj)
		return -ENOMEM;
	kref_init(&bj->kref);
	mutex_init(&bj->lock);
	spin_lock_init(&bj->uart_lock);
	INIT_DELAYED_WORK(&bj->alive, bitjig_alive);
	INIT_DELAYED_WORK(&bj->uart, bitjig_uart_work);
	bj->udev = usb_get_dev(udev);
	bj->intf = usb_get_intf(intf);
	bj->in = usb_rcvbulkpipe(udev, in->bEndpointAddress);
	bj->out = usb_sndbulkpipe(udev, out->bEndpointAddress);
	bj->line = -1;
	bj->tx = kmalloc(HEADER + BITJIG_MAX_TX, GFP_KERNEL);
	bj->rx = kmalloc(RX_SIZE, GFP_KERNEL);
	ret = kfifo_alloc(&bj->uart_tx, 4096, GFP_KERNEL);
	if (ret || !bj->tx || !bj->rx) {
		ret = -ENOMEM;
		goto err_free;
	}

	mutex_lock(&bj->lock);
	ret = bitjig_read_reg(bj, REG_ID, &value);
	if (ret) {
		/* The last program or driver may have been stopped in the middle of a command. */
		ret = usb_reset_device(udev);
		if (ret >= 0) {
			bj->broken = false;
			ret = bitjig_read_reg(bj, REG_ID, &value);
		}
	}
	if (!ret)
		ret = bitjig_read_reg(bj, REG_VERSION, &bj->version);
	if (!ret)
		ret = bitjig_read_reg(bj, REG_CLOCK, &bj->clock);
	mutex_unlock(&bj->lock);
	if (ret) {
		dev_err(&intf->dev, "no answer (%d)\n", ret);
		goto err_free;
	}
	if (value != ID_V1 || !bj->clock) {
		dev_err(&intf->dev, "unknown gateware %08x, this driver supports %08x\n", value, ID_V1);
		ret = -ENODEV;
		goto err_free;
	}
	usb_set_intfdata(intf, bj);

	bj->i2c.owner = THIS_MODULE;
	bj->i2c.algo = &bitjig_i2c_algo;
	bj->i2c.dev.parent = &intf->dev;
	bj->i2c.retries = 3;
	snprintf(bj->i2c.name, sizeof(bj->i2c.name), "bitjig at %s", dev_name(&udev->dev));
	i2c_set_adapdata(&bj->i2c, bj);
	ret = i2c_add_adapter(&bj->i2c);
	if (ret)
		goto err_intf;

	tty_port_init(&bj->port);
	bj->port.ops = &bitjig_port_ops;
	kref_get(&bj->kref);		/* the port's, given back by bitjig_uart_destruct */
	mutex_lock(&bitjig_lines_lock);
	for (ret = 0; ret < MAX_DEVICES && bitjig_lines[ret]; ret++)
		;
	if (ret < MAX_DEVICES) {
		bitjig_lines[ret] = bj;
		bj->line = ret;
	}
	mutex_unlock(&bitjig_lines_lock);
	if (bj->line < 0) {
		ret = -ENOSPC;
		goto err_port;
	}
	ttydev = tty_port_register_device(&bj->port, bitjig_tty, bj->line, &intf->dev);
	if (IS_ERR(ttydev)) {
		ret = PTR_ERR(ttydev);
		goto err_line;
	}

	ret = usb_register_dev(intf, &bitjig_class);
	if (ret)
		goto err_tty;
	dev_info(&intf->dev, "bitjig%d: gateware %u.%u.%u, i2c-%d, ttyBJ%d\n", intf->minor - bitjig_class.minor_base * !IS_ENABLED(CONFIG_USB_DYNAMIC_MINORS),
		 bj->version >> 16 & 255, bj->version >> 8 & 255, bj->version & 255, bj->i2c.nr, bj->line);
	return 0;

err_tty:
	tty_unregister_device(bitjig_tty, bj->line);
err_line:
	mutex_lock(&bitjig_lines_lock);
	bitjig_lines[bj->line] = NULL;
	mutex_unlock(&bitjig_lines_lock);
err_port:
	tty_port_put(&bj->port);
	i2c_del_adapter(&bj->i2c);
err_intf:
	usb_set_intfdata(intf, NULL);
err_free:
	kref_put(&bj->kref, bitjig_free);
	return ret;
}

static void bitjig_disconnect(struct usb_interface *intf)
{
	struct bitjig *bj = usb_get_intfdata(intf);

	usb_deregister_dev(intf, &bitjig_class);
	i2c_del_adapter(&bj->i2c);
	mutex_lock(&bitjig_lines_lock);
	bitjig_lines[bj->line] = NULL;
	mutex_unlock(&bitjig_lines_lock);

	mutex_lock(&bj->lock);
	bitjig_safe(bj);		/* if only the driver is being removed */
	bj->gone = true;
	mutex_unlock(&bj->lock);
	usb_set_intfdata(intf, NULL);
	tty_port_tty_hangup(&bj->port, false);
	tty_unregister_device(bitjig_tty, bj->line);
	cancel_delayed_work_sync(&bj->alive);
	cancel_delayed_work_sync(&bj->uart);
	tty_port_put(&bj->port);
	kref_put(&bj->kref, bitjig_free);
}

static int bitjig_suspend(struct usb_interface *intf, pm_message_t message)
{
	struct bitjig *bj = usb_get_intfdata(intf);

	cancel_delayed_work_sync(&bj->alive);
	cancel_delayed_work_sync(&bj->uart);
	mutex_lock(&bj->lock);
	bitjig_safe(bj);
	bj->broken = true;		/* nothing more until resume */
	mutex_unlock(&bj->lock);
	return 0;
}

static int bitjig_resume(struct usb_interface *intf)
{
	struct bitjig *bj = usb_get_intfdata(intf);

	mutex_lock(&bj->lock);
	bj->broken = false;
	if (bj->users)
		schedule_delayed_work(&bj->alive, 0);
	if (bj->uart_open)
		schedule_delayed_work(&bj->uart, 0);
	mutex_unlock(&bj->lock);
	return 0;
}

static int bitjig_pre_reset(struct usb_interface *intf)
{
	struct bitjig *bj = usb_get_intfdata(intf);

	if (!bj)			/* called from bitjig_probe */
		return 0;
	mutex_lock(&bj->lock);
	bj->broken = true;
	return 0;
}

static int bitjig_post_reset(struct usb_interface *intf)
{
	struct bitjig *bj = usb_get_intfdata(intf);

	if (!bj)
		return 0;
	bj->broken = false;
	mutex_unlock(&bj->lock);
	return 0;
}

static const struct usb_device_id bitjig_ids[] = {
	{ USB_DEVICE_INTERFACE_CLASS(0x1209, 0x0001, USB_CLASS_VENDOR_SPEC) },	/* pid.codes test ID */
	{ }
};
MODULE_DEVICE_TABLE(usb, bitjig_ids);

static struct usb_driver bitjig_driver = {
	.name = "bitjig",
	.id_table = bitjig_ids,
	.probe = bitjig_probe,
	.disconnect = bitjig_disconnect,
	.suspend = bitjig_suspend,
	.resume = bitjig_resume,
	.reset_resume = bitjig_resume,
	.pre_reset = bitjig_pre_reset,
	.post_reset = bitjig_post_reset,
};

static int __init bitjig_init(void)
{
	int ret;

	bitjig_tty = tty_alloc_driver(MAX_DEVICES, TTY_DRIVER_REAL_RAW | TTY_DRIVER_DYNAMIC_DEV);
	if (IS_ERR(bitjig_tty))
		return PTR_ERR(bitjig_tty);
	bitjig_tty->driver_name = "bitjig";
	bitjig_tty->name = "ttyBJ";
	bitjig_tty->type = TTY_DRIVER_TYPE_SERIAL;
	bitjig_tty->subtype = SERIAL_TYPE_NORMAL;
	bitjig_tty->init_termios = tty_std_termios;
	bitjig_tty->init_termios.c_cflag = B115200 | CS8 | CREAD | HUPCL | CLOCAL;
	bitjig_tty->init_termios.c_ispeed = 115200;
	bitjig_tty->init_termios.c_ospeed = 115200;
	tty_set_operations(bitjig_tty, &bitjig_tty_ops);
	ret = tty_register_driver(bitjig_tty);
	if (ret)
		goto err_put;
	ret = usb_register(&bitjig_driver);
	if (ret)
		goto err_tty;
	return 0;
err_tty:
	tty_unregister_driver(bitjig_tty);
err_put:
	tty_driver_kref_put(bitjig_tty);
	return ret;
}

static void __exit bitjig_exit(void)
{
	usb_deregister(&bitjig_driver);
	tty_unregister_driver(bitjig_tty);
	tty_driver_kref_put(bitjig_tty);
}

module_init(bitjig_init);
module_exit(bitjig_exit);
MODULE_DESCRIPTION("bitjig USB hardware debugger");
MODULE_LICENSE("GPL");
