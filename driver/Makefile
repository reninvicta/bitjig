# SPDX-License-Identifier: GPL-2.0-or-later
obj-m := bitjig.o
KDIR ?= /lib/modules/$(shell uname -r)/build
all:
	$(MAKE) -C $(KDIR) M=$(CURDIR) W=1 modules
install:
	$(MAKE) -C $(KDIR) M=$(CURDIR) modules_install
	depmod -a
check:
	$(MAKE) -C $(KDIR) M=$(CURDIR) C=2 modules
clean:
	$(MAKE) -C $(KDIR) M=$(CURDIR) clean
.PHONY: all install check clean
