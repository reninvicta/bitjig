/* SPDX-License-Identifier: GPL-2.0-or-later WITH Linux-syscall-note */
/* Interface between the bitjig driver and programs. Operations and registers are described in docs/PROTOCOL.md. */
#ifndef _UAPI_BITJIG_H
#define _UAPI_BITJIG_H
#include <linux/types.h>
#include <linux/ioctl.h>

#define BITJIG_MAX_TX 1024
#define BITJIG_MAX_RX 32768

struct bitjig_xfer {
	__u8  op;
	__u8  status;		/* out: the device's status byte */
	__u16 tx_len;
	__u32 arg;
	__u32 rx_len;		/* in: room in rx. out: bytes the device returned */
	__u32 reserved;		/* must be 0 */
	__aligned_u64 tx;
	__aligned_u64 rx;
};

/* One command and its reply. Returns 0 even if the device refuses the command: check status. */
#define BITJIG_XFER _IOWR('J', 0x40, struct bitjig_xfer)

struct bitjig_info {
	__s32 i2c_bus;		/* N in /dev/i2c-N */
	__s32 tty;		/* N in /dev/ttyBJN */
	__u32 version;		/* gateware version */
	__u32 reserved;
};
#define BITJIG_INFO _IOR('J', 0x41, struct bitjig_info)
#endif
