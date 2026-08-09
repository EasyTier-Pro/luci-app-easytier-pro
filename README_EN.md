# luci-app-easytier-pro

A native OpenWrt LuCI client for EasyTier Pro. It manages this router only and deliberately does not duplicate the full EasyTier Console UI.

## Features

- EasyTier Console device-code sign-in; OAuth tokens remain on the router and are never returned to the browser.
- Direct device enrollment token mode.
- Restore this device's key, select an existing shared key, or create a shared or dedicated key.
- Service, version, local node, peer summary, and redacted logs.
- All workspace networks on Overview, with independent join/leave actions for multiple networks.
- Per-network node lists and details; the browser receives only non-sensitive fields allowlisted by the router.
- Stable versions from Console, with Gitee-first and GitHub-fallback downloads.
- Exact-tag downloads for the Console-selected version, without querying GitHub or Gitee `latest`; while the current API has no checksum, archives, binaries, and versions are validated locally before replacement.
- Recoverable runtime updates with a durable transaction marker; interruptions, reboots, or an unavailable CLI/RPC restore the complete previous version.
- Connection changes use a durable transaction and shared runtime lock, preventing startup failures, power loss, or concurrent actions from leaving tokens and UCI state out of sync.
- A managed firewall zone bound to exact EasyTier TUN device names.

OpenWrt 22.03 and newer are supported. CI covers 22.03.7, 23.05.6, 24.10.8, and 25.12.5 with both IPK and APK outputs. Runtime architectures are `x86_64`, `aarch64`, `armv7`, `arm`, `mips`, and `mipsel`.

## Install and use

1. Install the built `luci-app-easytier-pro` package and dependencies.
2. Open **VPN → EasyTier Pro**.
3. Sign in with Console or paste a device enrollment token.
4. Choose an enrollment key. Reuse a shared key for ordinary multi-router setups, or choose a dedicated key when isolation is required.
5. The plugin installs the required runtime. After enrollment, use **Overview** to join this router to one or more workspace networks.

The default Console API is `https://api.console.easytier.net`. A custom HTTP endpoint requires the explicit insecure-HTTP setting. HTTPS certificate verification is never disabled.

## Security model

- `/etc/easytier-pro/bootstrap-token`: EasyTier enrollment token, mode `0600`.
- `/etc/easytier-pro/console-session.json`: Console access and refresh tokens, mode `0600`.
- `/etc/easytier-pro/machine-id`: persistent router identity.
- UCI contains non-secret settings only. Tokens are absent from procd arguments, ubus responses, and LuCI logs.
- EasyTier core console output is not forwarded to syslog, preventing the enrollment token in its configuration-server URL from entering system logs.
- Console Authorization headers are supplied through temporary mode-`0600` curl configuration files, not process arguments.
- Console refresh and sign-out are serialized across rpcd processes for refresh-token rotation. A session is cleared only on an explicit `invalid_grant`.
- Key secrets are read only by the router backend and never returned to the browser. Revoking a shared key disconnects every router using it.
- Router self-access from EasyTier is allowed by default. ET→LAN and LAN→ET forwarding are disabled by default. No WAN inbound port or masquerading rule is created.

OpenWrt backups may include `/etc/easytier-pro/`. Treat exported or transferred backups as credential-bearing sensitive files.

Console sign-out clears only the management session. **Disconnect router** stops the tunnel and deletes its device token while retaining the Console session.

## Build

Add this repository to an OpenWrt SDK feed, then run:

```sh
./scripts/feeds update -a
./scripts/feeds install -a
make package/luci-app-easytier-pro/compile V=s
```

Run local checks with:

```sh
./tests/run.sh
```

## Console backend requirement

Persistent sign-in requires `POST /api/v1/auth/device/refresh`. It accepts an `application/x-www-form-urlencoded` body containing only `refresh_token`; Console performs the refresh with its configured Casdoor confidential-client credentials.

Runtime versions are read only from the public `GET /api/v1/releases/latest` endpoint. `stable.version` is required. Console may also publish optional artifact metadata for each runtime architecture:

```json
{
  "stable": {
    "version": "v2.6.4",
    "artifacts": {
      "linux-x86_64": {
        "size": 12345678,
        "sha256": "64-character hexadecimal SHA-256"
      }
    }
  }
}
```

`size` is measured in bytes. The plugin verifies every size or SHA-256 value supplied by Console. Either field may be omitted; without them, the HTTPS download remains valid and the archive structure, binary executability, and version are checked before replacement. Other artifact keys are `linux-aarch64`, `linux-armv7`, `linux-arm`, `linux-mips`, and `linux-mipsel`.

## Non-goals

This plugin does not provide full network CRUD, expose a WAN management port, update the runtime automatically, or deploy/change EasyTier Console.

## License

Apache License 2.0. See [LICENSE](LICENSE).
