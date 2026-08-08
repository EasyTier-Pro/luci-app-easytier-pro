include $(TOPDIR)/rules.mk

PKG_NAME:=luci-app-easytier-pro
PKG_VERSION:=0.1.0
PKG_RELEASE:=1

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
