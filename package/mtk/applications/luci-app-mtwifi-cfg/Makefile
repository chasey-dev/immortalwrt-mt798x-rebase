#
# Copyright (C) hanwckf <hanwckf@vip.qq.com>
#
# This is free software, licensed under the GNU General Public License v2.
#

include $(TOPDIR)/rules.mk

LUCI_TITLE:=LuCI support for mtwifi-cfg
LUCI_DEPENDS:=+mtwifi-cfg-ucode
LUCI_PKGARCH:=all

PKG_VERSION:=1

define Package/luci-app-mtwifi-cfg/postinst
#!/bin/sh
[ -f /etc/uci-defaults/luci-app-mtwifi-cfg.default ] && sh /etc/uci-defaults/luci-app-mtwifi-cfg.default
exit 0
endef

include $(TOPDIR)/feeds/luci/luci.mk
