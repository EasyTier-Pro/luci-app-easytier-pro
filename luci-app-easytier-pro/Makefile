include $(TOPDIR)/rules.mk

PKG_NAME:=luci-app-easytier-pro
# OpenWrt 22.03 and 23.05 luci.mk ignore PKG_RELEASE for explicit versions.
PKG_VERSION:=0.1.0-r1
PKG_RELEASE:=

LUCI_TITLE:=LuCI client for EasyTier Pro
LUCI_DEPENDS:=+luci-base +kmod-tun +curl +ca-bundle +unzip +jsonfilter \
	+ucode +ucode-mod-fs
LUCI_PKGARCH:=all

PKG_LICENSE:=Apache-2.0
LUCI_MAINTAINER:=EasyTier Project

define Package/$(PKG_NAME)/conffiles
/etc/config/easytier-pro
endef

include $(TOPDIR)/feeds/luci/luci.mk

# call BuildPackage - OpenWrt buildroot signature
