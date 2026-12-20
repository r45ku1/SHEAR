# Stratum live ops checklist

Do not wipe `/var/lib/shear/testnet-v13-pool` (the pool unit's SHEAR_DATA). Do not invent a TLS certificate.

## Required unit env (tip)

Copy from `deploy/shear-pool.service` (the one pool unit; the v4 units are retired):

- `SHEAR_NETWORK=shear-testnet-v13` (the pool serves this book only and refuses to start
  without it: exit 2, `network_missing` / `network_unserved`)
- `SHEAR_STRATUM_BIND=127.0.0.1`
- `SHEAR_STRATUM_AUTH=1`

Dev dest-only (`SHEAR_STRATUM_BIND=0.0.0.0`, `SHEAR_STRATUM_AUTH=0`) is local-only. Production / fleet binds loopback.

## Confirm live

```
GET http://127.0.0.1:8088/api/stats
```

Must show `stratumBind` = `127.0.0.1` (not `0.0.0.0`) and `loginAuth` = `ed25519` (not `dest-only`) when AUTH is on.

`alerts.stratumDrift` is true when bind is non-loopback **and** `SHEAR_STRATUM_AUTH≠1`. Loopback or `AUTH=1` does not trip it. Prod profile (`SHEAR_STRATUM_PROD_PROFILE=1` or `SHEAR_NETWORK=shear-v1`) refuse-starts on that same condition; testnet soak still boots and only alerts. Optional `stratumConfigSource` is `unit` (loopback+AUTH) or `drop-in` (soak override). `stratumCleartext=true` stays until a TLS terminator is in front.

## Reload

On the pool box (`shear-pool`):

```
sudo bash /opt/shear/deploy/reload-stratum-units.sh
```

Success prints `ok: live stats match tip BIND+AUTH units`. Fail prints `FAIL:` and a non-zero exit.

A refusal comes before any restart, but after `systemctl daemon-reload`: the refused unit or drop-in
is already loaded, and the next automatic restart would use it. Fix or remove that drop-in, run
`systemctl daemon-reload` again, then rerun this tool.

## TLS in front

The pool unit opens its own TLS listener on `127.0.0.1:1113` for the stream edge (`deploy/nginx-stratum-edge.conf`), reading `SHEAR_STRATUM_TLS_CERT` and `SHEAR_STRATUM_TLS_KEY` (`/etc/shear/stratum-tls/fullchain.pem` and `privkey.pem` in `deploy/shear-pool.service`). Place both files before the unit starts: with `SHEAR_STRATUM_PROXY_PROTOCOL=tls` and no cert or key the pool refuses to start (exit 2, `stratum_proxy_no_tls`).

Optional: terminate TLS on nginx/Caddy in front of `127.0.0.1:1111` (`pool/deploy/nginx-stratum-tls.conf`). This tree does not ship certificates. `stratumCleartext=true` on `/api/stats` is a warning, not a pass.

## Live fleet drop-in (testnet soak)

Helsinki pool (`shear-pool`) may have `/etc/systemd/system/shear-pool.service.d/testnet-stratum.conf` setting `SHEAR_STRATUM_BIND=0.0.0.0` and empty `SHEAR_STRATUM_AUTH` so dest-only ShearK can hit public `:1111`. That drop-in wins over the landed unit. Do **not** delete it or restart onto loopback+AUTH until a TLS terminator is in front of `127.0.0.1:1111`. This tree does not ship certificates.

## Do not

- Do not set `SHEAR_MAINNET_EMIT=1`
- Do not recut older ShearK tags
- Do not bind stratum to `0.0.0.0` on a production fleet without a documented testnet drop-in
- Do not wipe `/var/lib/shear/testnet-v13-pool` for a BIND/AUTH reload
- Do not enable dest-ban without ownership once AUTH is on (signed login is dest ownership; dest-only tags are not)
