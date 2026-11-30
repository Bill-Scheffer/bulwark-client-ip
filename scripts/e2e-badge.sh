#!/usr/bin/env bash
# End-to-end against the BUILT image: the notification badge (Android's status-bar icon) is its own image, never the
# opaque PWA icon. Upstream's since 1.22.0 (#915, /api/notification-badge, NOTIFICATION_BADGE_URL), which retired our
# 0004 (PWA_BADGE_URL) in MainThrive MAI-1546; kept as a guard. With NOTIFICATION_BADGE_URL set the badge is that image,
# and the shipped service worker asks for it in every notification. Without it, the badge is the bundled mark, still
# not the icon.
set -euo pipefail
IMAGE="$1"
cleanup() { docker rm -f e2e-badge e2e-badge-off >/dev/null 2>&1 || true; }
trap cleanup EXIT
cleanup

start() { # name, extra env...
  local name=$1; shift
  docker run -d --name "$name" -e JMAP_SERVER_URL=https://mail.example.test -e SESSION_SECRET="$(openssl rand -hex 32)" \
    -e PWA_ICON_URL=/icon-512x512.png "$@" "$IMAGE" >/dev/null
  for _ in $(seq 1 60); do
    docker exec "$name" node -e 'fetch("http://127.0.0.1:3000/api/health").then(r=>process.exit(r.ok?0:1)).catch(()=>process.exit(1))' 2>/dev/null && return 0
    sleep 1
  done
  docker logs "$name" | tail -20; echo "::error::$name did not become healthy"; exit 1
}
# sha256 of each URL's body, "status:hash", one per line
hashes() {
  docker exec "$1" node -e '
    const crypto = require("crypto");
    (async () => {
      for (const p of process.argv.slice(1)) {
        const r = await fetch("http://127.0.0.1:3000" + p);
        const b = Buffer.from(await r.arrayBuffer());
        console.log(r.status + ":" + crypto.createHash("sha256").update(b).digest("hex"));
      }
    })()' /api/pwa-icon/192 /api/notification-badge
}

echo "== with NOTIFICATION_BADGE_URL: the badge is its own image, the icon is unchanged"
start e2e-badge -e NOTIFICATION_BADGE_URL=/icon-maskable-dark-512x512.png
mapfile -t on < <(hashes e2e-badge)
echo "icon ${on[0]}  badge ${on[1]}"
[ "${on[0]%%:*}" = 200 ] && [ "${on[1]%%:*}" = 200 ] || { echo "::error::the icon and badge routes did not answer 200"; exit 1; }
[ "${on[0]}" != "${on[1]}" ] || { echo "::error::the badge is the same image as the icon"; exit 1; }

echo "== the shipped service worker asks for the badge in every notification, and never for the plain icon"
sw=$(docker exec e2e-badge node -e 'fetch("http://127.0.0.1:3000/sw.js").then(r=>r.text()).then(t=>process.stdout.write(t))')
grep -qF 'const NOTIFICATION_BADGE = `${BASE_PATH}/api/notification-badge`;' <<<"$sw" \
  || { echo "::error::the service worker does not name /api/notification-badge"; exit 1; }
n_badge=$(grep -cF 'badge: NOTIFICATION_BADGE,' <<<"$sw" || true)
n_plain=$(grep -cE 'badge: `\$\{BASE_PATH\}/api/pwa-icon' <<<"$sw" || true)
echo "badge lines naming NOTIFICATION_BADGE: $n_badge; naming the PWA icon: $n_plain"
[ "$n_badge" -ge 4 ] && [ "$n_plain" = 0 ] || { echo "::error::a notification's badge is not the badge route"; exit 1; }

echo "== without NOTIFICATION_BADGE_URL: the badge is the bundled mark, a different image again, and still not the icon"
start e2e-badge-off
mapfile -t off < <(hashes e2e-badge-off)
echo "icon ${off[0]}  badge ${off[1]}"
[ "${off[1]%%:*}" = 200 ] || { echo "::error::the default badge did not answer 200"; exit 1; }
[ "${off[0]}" != "${off[1]}" ] || { echo "::error::without NOTIFICATION_BADGE_URL the badge is the icon"; exit 1; }
[ "${off[1]}" != "${on[1]}" ] || { echo "::error::the badge did not change with NOTIFICATION_BADGE_URL set"; exit 1; }
[ "${off[0]}" = "${on[0]}" ] || { echo "::error::the icon changed with NOTIFICATION_BADGE_URL set"; exit 1; }
echo "e2e badge: OK"
