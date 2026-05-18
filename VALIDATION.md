# AmneziaWG parameter validation

One validation contract for the layers of the AmneziaWG integration:

- `luci-proto-amneziawg` (LuCI, `protocol/amneziawg.js`);
- the `amneziawg-tools` service handler (`files/amneziawg.uc`, netifd);
- upstream `amneziawg-tools` (`src/config.c`, configuration parsing);
- the kernel module `amneziawg-linux-kernel-module` (`src/netlink.c`,
  `device.c`, `send.c`, `receive.c`, `junk.c`).

Tools and the kernel are the source of truth for what a configuration can
do. LuCI repeats their checks early so the user sees a clear error before
the configuration is applied. The service handler follows the OpenWrt master
`wireguard.uc` handler: it translates UCI options into the awg configuration
and applies it with `awg syncconf`, validates the WireGuard peer values
(keys, endpoint ports and resolution, persistent keepalive; the keepalive
also accepts the AWG 3.1 `N-M` range) and omits a bad peer field instead of
taking the whole interface down; AmneziaWG-specific
interface options are forwarded without validation. Runtime enforcement of
the AWG options belongs to `amneziawg-tools` and the kernel.
In addition, the contract has a small set of explicit strict-policy checks,
marked `(P)` below; they reject configurations that current tools and the
kernel accept for reasons given in the policy section. Without those `(P)`
rules, LuCI mirrors the checks of tools and the kernel once the tools bugs
listed below are fixed; today LuCI is also stricter on decimal integer
ranges than the current tools and on CPS grammar than the current kernel,
enforces canonical Base64 keys as the tools do (the kernel checks only the
length), and on existing interfaces the kernel keeps omitted attributes
(see the retention section). Rule 2 (`Jmin <= Jmax`) is rejected
unconditionally by LuCI and amneziawg-go, while tools and the kernel do not
reject it yet; the proposed tools check treats missing values as 0 and the
proposed kernel safety check only applies when `jc && jmax`.

The contract is written against `amneziawg-tools` `v3.1.20260812` and
`amneziawg-linux-kernel-module` `v3.1.20261113-02`. It also takes into account
`docs.amnezia.org/documentation/amnezia-wg/`, `amneziawg-go/README.md` and
`device/uapi.go`, and the Amnezia client checks.

State: LuCI implements all hard rules below and is the user-facing validator;
the service handler performs no validation and only passes the UCI options
to `awg syncconf`, like the vanilla WireGuard handler. `tests/luci/browser.js`
covers all hard rules and the AWG option handling on the LuCI side
(import/export, rpcd and status page), while `tests/package-tests.sh` checks
that the service forwards every AWG option without validation (booleans are
normalized) and omits unset ones.
Missing tools and kernel checks are proposed upstream together with the
existing tools bugs that weaken the contract; the first upstream changes to
send to `amneziawg-tools` are the `parse_uint16` overflow fix, the
`Jmin <= Jmax` check and the `S1`-`S4 >= 12` check with
`HeaderProtectionKey`.

## Types and formats

- `uint16`: decimal integer `0..65535`; for `Jc`/`Jmin`/`Jmax`/`S1`-`S4` `0`
  disables the mechanism, while for the timer `u16 range` options a zero
  range (`0` or `0-0`) means unset and falls back to the standard constant
  (see the timer section); for `ContentPaddingAddition` and
  `PersistentKeepalive`, `0` disables the feature; for `H1`-`H4`, `0` is an
  ordinary header value.
- `u16 range`: `N` or `N-M`, `0 <= N <= M <= 65535`. Applies to
  `ContentPaddingAddition`, `RekeyAfterTime`, `RekeyTimeout`,
  `RejectAfterTime`, `KeepaliveTimeout`, `MaxHandshakeAttempts` and
  `PersistentKeepalive`.
- `u32 range`: `N` or `N-M`, `0 <= N <= M <= 4294967295`.
- `bool`: `on` / `off` or `1` / `0` in LuCI configuration import
  (case-insensitive for words; UCI always `1` / `0`; omitted key means off
  for a fresh device). Malformed values are rejected before form/UCI changes.
- `HeaderProtectionKey`: canonical Base64 of exactly 32 bytes (44 characters
  ending with `=`; the last non-padding base64 character must have its two
  low padding bits clear, as required by `amneziawg-tools`
  `key_from_base64()`).

A missing numeric value is treated as 0, and a missing `H1`-`H4` field as
1/2/3/4, only when the effective configuration is complete. On an existing
interface the kernel keeps attributes that are not sent, see the section
"Existing interfaces and syncconf retention" below.

## Hard errors

| # | Rule | LuCI | service | tools | kernel |
|---|------|------|---------|-------|--------|
| 1 | `Jc`, `Jmin`, `Jmax`, `S1`-`S4` are decimal `uint16` (`0..65535`) | `and(uinteger,range(0,65535))` + `awgCheckUint16` | pass through | `parse_uint16` exists, but 64-bit overflow bug: on 64-bit targets `uint32_t ret = strtoul(...)` truncates values `<= ULONG_MAX` modulo `2^32` (`4294967296`->0, `4294967297`->1) before the `UINT16_MAX` check; values above `ULONG_MAX` saturate to `ULONG_MAX` and are rejected; invalid non-empty values `exit(1)` | `NLA_U16` |
| 2 | `Jmin <= Jmax` after resolving missing values as 0 (also rejects `Jmin > 0` without `Jmax`) | error | pass through | add | add: safety `if (jc && jmax && jmin > jmax) return -EINVAL`; amneziawg-go rejects `jmin > jmax` unconditionally (`device/uapi.go`) |
| 3 | `(P)` `Jc > 0` requires `Jmax > 0` | error | pass through | add | not required (junk disabled, safe) |
| 4 | `(P)` `148+S1`, `92+S2`, `64+S3`, `32+S4` must be pairwise distinct | error | pass through | add | optional |
| 5 | with `HeaderProtectionKey`: `S1`-`S4` are set and each `>= 12` (effective values, missing = 0) | error | pass through | add | exists (both present-attr checks and the effective check before `awg_header_protection_set_key()`) |
| 6 | `H1`-`H4`: `u32 range`, `0..4294967295`; effective ranges (missing field = 1/2/3/4) must not overlap | format + overlap with 1/2/3/4 | pass through | format exists (`u32_range_from_string`, see the proposed tools fixes below); add overlap with 1/2/3/4 | packed `NLA_U64` range; overlap exists, with resolved defaults for a fresh device |
| 7 | `HeaderProtectionKey` is a valid Base64 32-byte key | error (canonical) | pass through | `parse_key` exists (`key_from_base64()` rejects non-canonical padding) | exact 32-byte length exists |
| 8 | `I1`-`I5`: CPS syntax `<b 0xHEX>`, `<c>`, `<t>`, `<r N>`, `<rc N>`, `<rd N>` (non-empty even `HEX`, `N >= 0`); total packet length `<= 65535`; at most one `<t>` (documentation marks `<t>` unique) and one `<c>` `(P)` | error | pass through | add | parser accepts tags `b/c/t/r/rc/rd` and the 65535 total, but is lenient: it ignores leading/trailing text, accepts strings with no tags or a missing `>` (e.g. `I1=abc`, `<r 10`), accepts a leading `+` in `N` and in `<b>` hex chunks via `kstrtoint`/`kstrtou8` (`-N` is rejected by the `len < 0` check, while `-0` and `<b 0x+1>` are accepted), and allows duplicates |
| 9 | u16 range fields (see Types) are `N` or `N-M`, `0..65535`, `N <= M` | `awgCheckU16Range` (also `PersistentKeepalive`) | pass through | `u16_range_from_string` exists, but accepts up to `UINT32_MAX` and truncates via `u16_range_init` (e.g. `70000` becomes `4464`, `65530-70000` becomes an inverted range); add the `UINT16_MAX` bounds (the existing `hi < lo` check runs before truncation) | `NLA_U32` packed u16 range; add a `lo <= hi` check |
| 10 | `RandomTrailers`, `DisableCookies` are `bool` | checkbox + strict import | normalizes with `config_get_bool` | `parse_bool` exists (also accepts numeric values; `uint32_t` truncation/saturation quirks, see tools fixes below) | `NLA_U8` (any non-zero byte is accepted as true) |

Basis of the checks:

- rule 1: `amneziawg-tools/src/config.c` (`parse_uint16`), kernel
  `src/netlink.c` (`NLA_U16`);
- rule 2: `amneziawg-go/README.md` (`Jmin <= Jmax`), `device/uapi.go`
  rejects `jmin > jmax`; kernel `src/send.c`, with `jc && jmax`,
  `buffer = kzalloc(wg->jmax)` and
  `junk_packet_size = (u16)get_random_u32_inclusive(wg->jmin, wg->jmax)`;
  with `jmin > jmax` the subtraction in `get_random_u32_inclusive`
  underflows (Linux `floor + get_random_u32_below(ceil - floor + 1)`), the
  cast can exceed `jmax`, and `get_random_bytes(buffer, junk_packet_size)`
  writes past the buffer; `kzalloc` return is not checked either;
- rule 5: `src/netlink.c` checks every present `S1`-`S4` attr and then, when
  `WGDEVICE_A_HEADER_PROTECTION_KEY` is present, checks the effective
  `init_padding`, `resp_padding`, `cookie_padding`, `transport_padding`
  before `awg_header_protection_set_key()`; `HEADER_PROTECTION_NONCE_SIZE`
  is 12 in `src/header_protection.h`; tools does not check this;
- rule 6: defaults 1/2/3/4 in `src/device.c`; overlap checks in
  `src/netlink.c`; docs require non-overlapping `H1`-`H4`;
- rule 8: `src/junk.c` (`jp_spec_setup`, `JP_MAX_PACKET_SIZE 65535`, tags
  `b/c/t/r/rc/rd`); docs mark `<t>` unique and limit `<r>/<rc>/<rd>` to
  1000 bytes, but the kernel does not enforce the 1000 limit; `<c>` is a
  kernel extension not in the documentation table;
- rule 9: `amneziawg-tools/src/type.c` (`u16_range_from_string`),
  `src/config.c` (`PersistentKeepalive` uses the same function); kernel
  `NLA_U32` in `src/netlink.c`.

## Strict-policy rules `(P)`

These intentionally reject configurations that tools and the kernel accept;
they are proposed upstream but are not required for kernel correctness:

- **rule 3** (`Jc > 0` requires `Jmax > 0`): the kernel sends junk only when
  `jc && jmax`, so such a configuration silently disables junk. The docs
  say a value of `0` disables a mechanism, so this can also be read as a
  valid disable; the contract asks for an explicit `Jc = 0` instead.
  amneziawg-go accepts it and sends zero-length junk packets.
- **rule 4** (packet size collision): the Amnezia client rejects equal
  sizes (`isPacketSizeEqual`); the `RandomTrailers` documentation warns
  about random sizes being interpreted incorrectly. The kernel and
  amneziawg-go compare the length together with the `H1`-`H4` header range,
  and with valid non-overlapping ranges a collision does not misclassify a
  packet in those implementations.
- **rule 8** duplicate `<c>`: `<c>` is undocumented and the kernel allows
  duplicates; a second `<c>` repeats the same counter value. Duplicate `<t>`
  is rejected based on the documentation.

These rules are part of the contract and are proposed upstream as well
(tools, and the kernel where applicable).

## Existing interfaces and syncconf retention

The rules above describe a complete effective configuration. The kernel
updates only attributes that are sent (`src/netlink.c`: `if (attrs[WGDEVICE_A_...])`); attributes that are omitted keep their current
value. The service builds the AWG configuration from UCI and omits empty
options, so clearing an option in LuCI does not necessarily reset the kernel
value until the interface is recreated. In particular `HeaderProtectionKey`
and `I1`-`I5` cannot be cleared through a plain config replacement in the
current tools. Consequences: after removing `H1` from UCI the kernel may
still use the old `H1` value, so it can reject a config that LuCI resolved
with the fresh-device default; `HeaderProtectionKey` and `I1`-`I5` can also
persist. Proposed fix: the service should send explicit defaults for
`Jc`/`Jmin`/`Jmax`/`S1`-`S4` (0), `H1`-`H4` (1/2/3/4), u16 range fields
(0) and bools (0/1), and recreate the interface (or document the
limitation) for `HeaderProtectionKey`/`I1`-`I5`. This is not implemented
yet. In addition, `wg_set_device()` applies fields incrementally, so a later
validation error (for example an `H` overlap, an `I` parse error or the
`Hpk` effective padding check) can leave earlier J/S/H/I/timer updates
applied; treat a failed update as potentially partial. Another consequence of
the retention: after clearing `HeaderProtectionKey` in UCI the kernel keeps
`has_protection = true`, so a later update that sends `S1`-`S4 < 12` is still
rejected even though Hpk is empty in UCI.

## Protocol timer consistency (proposed)

Not part of the hard checks yet. A zero packed range (`0` or `0-0`) falls
back to a standard WireGuard constant in most paths: `RekeyAfterTime` 120 in
`src/send.c`, `RejectAfterTime` 180, `RekeyTimeout` 5, `KeepaliveTimeout` 10
and `MaxHandshakeAttempts` 18 (`MAX_TIMER_HANDSHAKES = 90 / 5`). Note that
`src/timers.c` uses `REJECT_AFTER_TIME` (180) when `rekey_after_time` is zero
for the handshake give-up key-material timer, and uses configured
`rekey_after_time` in that path instead of `reject_after_time`; the
session-derived key-material timer uses `reject_after_time` (fallback 180),
while the send-side last-minute handshake trigger (`key_fresh_timeout()` in
`src/send.c`) uses `rekey_after_time` (fallback 120). A non-zero range
(`0-10`) is not zero; different paths use `u16_range_lo`,
`u16_range_hi` or `u16_range_pick_one` as appropriate (for example
`keepalive_timeout` uses the upper bound in `src/timers.c`).

| Rule | Basis |
|------|-------|
| `RejectAfterTime` (minimum) > `KeepaliveTimeout` (lower bound) + `RekeyTimeout` (lower bound) | `key_fresh_timeout()` in `src/receive.c` computes `(reject? pick(reject):180) - (keepalive? u16_range_lo(keepalive):10) - (rekey_timeout? u16_range_lo(rekey_timeout):5)`; a non-positive result makes a key look expired immediately |
| standard ordering `RekeyAfterTime` < `RejectAfterTime` | recommended timer ordering (WireGuard constants: REKEY_AFTER_TIME 120, REJECT_AFTER_TIME 180), not kernel rejection logic: data key send/receive age is checked against the compile-time `REJECT_AFTER_TIME` constant (`src/send.c`, `src/receive.c`); the send-side last-minute handshake trigger uses `RekeyAfterTime` (fallback 120), the receive-side one uses `RejectAfterTime - KeepaliveTimeout(lo) - RekeyTimeout(lo)`, the session-derived key-material timer uses `RejectAfterTime` (fallback 180), and the handshake give-up key-material timer uses `RekeyAfterTime` (fallback 180) (`src/timers.c`) |

## Recommendations (not errors)

Shown in LuCI field descriptions and the README, but never reject a
configuration:

- `Jc`: recommended range 4-12 (`amneziawg-go/README.md`);
- `H1`-`H4` compatibility values: the documentation says the custom header
  of a message is disabled when its value is 1/2/3/4; the kernel overlap
  check still treats them as ranges;
- with `HeaderProtectionKey`: the documentation recommends leaving
  `H1`-`H4` at 1, 2, 3, 4;
- `Jmax` above the interface MTU (and large `S1`-`S4`, `I1`-`I5`): may
  fragment the packet and look suspicious to DPI; the IPv4 UDP payload limit
  is 65507 bytes;
- `RandomTrailers = on` with different `S1`-`S4`: the documentation
  recommends equal prefixes;
- `<r>`, `<rc>`, `<rd>` tags longer than 1000 bytes (documentation, not
  enforced by the kernel);
- empty tags `<r 0>`, `<rc 0>`, `<rd 0>` (add nothing);
- duplicate identical strings among `I1`-`I5`;
- integer grammar: tools accepts `+5`, `-0` and leading zeros, and the
  service forwards the original spelling unchanged; LuCI accepts decimal
  digits only.

## Changes per layer

### LuCI (`generate.py` -> `protocol/amneziawg.js`) - done

- `AWG_OPTS`: `Jc`, `Jmin`, `Jmax`, `S1`-`S4` use
  `and(uinteger,range(0,65535))`, and their validators additionally require
  `/^\d+$/` (`awgCheckUint16`), rejecting `-0`/`-00` and `+0` (decimal
  fractions are rejected by the datatype);
- validators: `Jmin <= Jmax` with missing values as 0, `Jc > 0` requires
  `Jmax > 0` (both on `Jc` and `Jmax`), packet size collision, header
  protection minimum, `H1`-`H4` overlap including defaults 1/2/3/4, CPS
  syntax/size and duplicate `<t>`/`<c>`, `u16 range` including
  `PersistentKeepalive`, canonical 32-byte Base64 key;
- field descriptions show the uint16 range and the `Jc` recommendation.

### Service (`amneziawg-tools/files/amneziawg.uc`) - done

The service handler is based on the OpenWrt master `wireguard.uc` ucode
handler and translates the UCI options into the awg configuration and
applies it with `awg syncconf`. The AWG interface options are forwarded
without validation (booleans are normalized with `config_get_bool`
semantics); WireGuard peer fields (keys, endpoint port/host resolution and
persistent keepalive) are validated as upstream does and a refused field is
logged and omitted; for `PersistentKeepalive` the validator additionally
accepts the AWG 3.1 `N-M` range. The handler also starts and stops the per-interface
`amneziawg_watchdog` service when `watchdog=1` and a peer has a hostname
endpoint. Runtime validation of the AWG options belongs to
`amneziawg-tools` and the kernel. The three checks that were previously
added early in the shell proto handler (`parse_uint16` overflow,
`Jmin <= Jmax` and `S1`-`S4 >= 12` with `HeaderProtectionKey`) are to be
proposed upstream to `amneziawg-tools` instead. LuCI remains the full
user-facing validator.

### Upstream `openwrt/luci` (WireGuard RPC) - proposed

- `protocols/luci-proto-wireguard/root/usr/share/rpcd/ucode/luci.wireguard`:
  the peer dump parser tests `record[3] != '(none)'` before splitting
  `record[4]` into `allowed_ips`. Index 3 is Endpoint, index 4 is AllowedIPs.
  A peer without an endpoint can still have configured AllowedIPs. Also,
  an endpoint with no AllowedIPs currently produces `['(none)']` instead
  of an empty array. Change the guard to
  `record[4] != '(none)' && length(record[4])`.
- Regression: check all four combinations of present/absent Endpoint and
  present/absent AllowedIPs, including multiple IPv4/IPv6 prefixes; the
  parsed AllowedIPs list must be independent of Endpoint. Check both RPC
  output and the peer details display.
- The same code is inherited by `luci.amneziawg`. Submit the fix to vanilla
  WireGuard LuCI first and regenerate the AmneziaWG package after merge;
  do not add an AmneziaWG-specific workaround to the current PR.

### Upstream `amneziawg-tools` (`src/config.c`, `src/type.c`, `src/ipc-linux.h`,

`src/netlink.h`) - proposed

- fix `parse_uint16()` overflow (parse into `unsigned long`/check
  `errno`/bound before narrowing to `uint16_t`);
- fix `u16_range_from_string()` to reject values above `UINT16_MAX`
  (`PersistentKeepalive` included) and check `strtoul` errno/overflow
  (`4294967296` and `-1` saturate on 32-bit targets); the existing `hi < lo`
  check runs before truncation;
- fix `u32_range_from_string()`: no `errno`/overflow check, so on 32-bit
  targets `4294967296` or `-1` ends up as `4294967295`; `+` and leading
  whitespace are accepted by `strtoul`; apply the same `UINT32_MAX`/errno
  bounds check as for the other parsers;
- restrict `parse_bool()` to `on`/`off` (or `0`/`1`): currently it accepts any
  decimal digits and wraps/saturates through `uint32_t` (`4294967296` becomes
  `false` on 64-bit, `UINT32_MAX` becomes `true` on 32-bit);
- add `Jmin <= Jmax` (missing = 0), `Jmin`/`Jc` without `Jmax`, packet size
  collisions (P), `S1`-`S4 >= 12` with `HeaderProtectionKey` (effective),
  `H1`-`H4` overlap with defaults 1/2/3/4, CPS validation of `I1`-`I5` and
  duplicate `<t>`/`<c>`;
- **CPS Netlink serialization bounds** (static source review of
  `v3.1.20260812`): `kernel_set_device()` in `src/ipc-linux.h` serializes
  I1-I5 with unchecked `mnl_attr_put_strz()`. In `src/netlink.h`, the
  Netlink buffer has a finite capacity and `mnl_attr_put()` copies the
  attribute payload without checking the remaining capacity. A valid CPS
  packet size does not imply a fitting text representation or message.
  Long signatures, or their combined serialized size, can exceed the
  allocated buffer. This is a potential out-of-bounds write in userspace;
  no crashing input was executed during the review. Add checked attribute
  serialization before copying, accounting for the complete message,
  alignment, terminator, attribute length and remaining capacity. Reject
  unrepresentable configurations cleanly before sending the request, or
  implement safe message splitting where the kernel ABI permits it. Do not
  treat an arbitrary LuCI text limit as the fix for the tools bug.
  Regression: test individually long and combined CPS strings, boundary
  lengths, normal signatures and clean rejection before any write/send;
  run the serializer tests with ASan/UBSan and verify ordinary valid
  configurations still work. This is a separate tools PR from the existing
  CPS grammar and generated packet-size checks.
- existing `parse_uint16` and `parse_key` types match the contract apart from
  the bugs above; `u16_range`/`u32_range`/`parse_bool` need the fixes above.
- `AdvancedSecurity` is a per-peer `[Peer]` option in tools (`src/config.c`,
  CLI `advanced-security`), but the kernel module only accepts and echoes the
  flag without per-peer state/effect, and the userspace UAPI rejects a peer
  with `WGPEER_HAS_AWG`; this package intentionally does not expose it.
- tools parser notes (not AWG range bugs): keys and `[Interface]`/`[Peer]`
  are case-insensitive; empty values are rejected (`Line unrecognized`);
  `parse_uint16` calls `exit(1)` on a non-numeric/out-of-range value and
  `parse_bool` calls `exit(1)` on numeric garbage, while a non-numeric boolean
  makes the line fail (`Configuration parsing error`);
  spaces are preserved inside `I1`-`I5` values only when the line starts with
  the key at column 0; duplicate `I1`-`I5` overwrites without freeing (low
  leak). Base WireGuard options outside the AWG contract have their own
  inherited parser quirks (`parse_fwmark` saturation to `UINT32_MAX` on
  32-bit targets, `parse_port` accepting service names, `AllowedIPs`
  host-bit warning only).

### Upstream `amneziawg-linux-kernel-module` - proposed

- **safety fix `Jmin > Jmax`**: validate in `src/netlink.c`
  (`wg_set_device`) and reject with `-EINVAL` when
  `jc && jmax && jmin > jmax` (OOB write described under rule 2; Go rejects
  `jmin > jmax` unconditionally). `wg_packet_send_handshake_initiation()` in
  `src/send.c` returns `void`, so at minimum guard the junk block with
  `wg->jmin <= wg->jmax`; also check the `kzalloc` return value;
- **timer fix**: in `src/timers.c`, use `reject_after_time` (fallback
  `REJECT_AFTER_TIME`) instead of `rekey_after_time` for the handshake
  give-up key-material timer, matching the session-derived timer;
- validate all AWG fields before mutating device state: `wg_set_device()`
  currently applies fields incrementally and a later error leaves earlier
  updates applied;
- validate packed ranges for `lo <= hi` in `netlink.c`: `H1`-`H4`
  (`NLA_U64`), all six u16-range interface attributes and peer
  `PersistentKeepalive` (`NLA_U32`) currently accept inverted ranges directly
  over netlink (the tools bug can also produce them); malformed `lo > hi`
  reaches `u32_range_pick_one`/`u16_range_pick_one` ->
  `get_random_u32_inclusive` underflow;
- CPS parser: reject leading/trailing text, missing `>`, empty values and
  strings with no parsed tags (require at least one valid tag; today
  `jp_parse_tags()` ignores failures of `strsep` and accepts `I1=abc`,
  `<r 10`); reject leading `+` signs in `N` and in `<b>` hex chunks (today
  `+N` and `<b 0x+1>` are accepted; negative `N` is already rejected except
  `-0`); reject duplicate `<t>`/`<c>` (optional);
- bool attributes are `NLA_U8` with no 0/1 mask (any non-zero is true);
  consider `NLA_POLICY_MAX`/`NLA_POLICY_RANGE` or documenting it;
- keep the existing effective `S1`-`S4 >= 12` check, `H1`-`H4` overlap
  check and key length check; packet size collision check is optional
  (client parity, not needed for kernel classification).

## Examples

Valid (WireGuard-compatible mode):

```
Jc = 0
Jmin = 0
Jmax = 0
S1 = 0
S2 = 0
S3 = 0
S4 = 0
H1 = 1
H2 = 2
H3 = 3
H4 = 4
```

Valid (junk with range 0..Jmax):

```
Jc = 4
Jmin = 0
Jmax = 205
```

Invalid:

- `Jmin = 40` without `Jmax` (rule 2: 40 > 0);
- `Jc = 4` with `Jmax = 0` (rule 3, policy);
- `Jmin = 100`, `Jmax = 50` (rule 2);
- `S1 = 0`, `S2 = 0`, `S3 = 0`, `S4 = 116`: `148+0 = 148`,
  `32+116 = 148` (rule 4, policy);
- `HeaderProtectionKey` set with `S4 = 0` (rule 5);
- `H1 = 2` with `H2` unset (default `2`) (rule 6);
- `I1 = <r 10><t><t>` (two `<t>`, rule 8);
- `I1 = <c><c>` (two `<c>`, rule 8, policy);
- `I1 = <b 0x123>` (odd hex, rule 8);
- `RekeyAfterTime = 70000` (rule 9; rejected by LuCI, currently accepted
  and truncated by tools, passed through by the service).
