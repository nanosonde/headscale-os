#!/usr/bin/env bash
# Backup and restore test of a built image, without booting it:
#   backup-test.sh [target]      (in the build container, scripts/docker-build.sh --run)
# Runs the image's own headscale-os-backup (proot), and restores the result with
# scripts/prepare-data-disk.sh --restore.
. "$(dirname "$0")/image-env.sh"
trap 'rm -rf "$W"' EXIT
D="$R/data"; : > "$STATE/data-ok"
dev() { "${PROOT[@]}" /usr/bin/env PATH=/usr/sbin:/usr/bin:/sbin:/bin TZ=UTC /bin/sh -c "$1"; }

log "A configured data disk"
check "without a database: refused, --auto has nothing to do" t '! dev headscale-os-backup && dev "headscale-os-backup --auto"'
mkdir -p "$D/headscale/acme" "$D/headscale/my files" "$D/ssh" "$D/wireguard" "$D/log" "$D/etc/config" "$D/lost+found"
dev "sqlite3 /data/headscale/db.sqlite \"create table u(n); insert into u values ('alice'),('bob')\""
echo "server_url: https://vpn.example.com" > "$D/headscale/config.yaml"
echo noise > "$D/headscale/noise_private.key"; echo cert > "$D/headscale/acme/vpn.example.com+rsa"
echo extra > "$D/headscale/my files/extra records.json"
printf 'SSH_ENABLE="1"\n' > "$D/etc/headscale-os.conf"
echo "config system" > "$D/etc/config/system"
echo "ssh-ed25519 AAAA test" > "$D/ssh/authorized_keys"; echo host > "$D/ssh/dropbear_ed25519_host_key"
echo wg > "$D/wireguard/private.key"; echo 00040123456789abcdef0123456789abcdef > "$D/duid"; echo log > "$D/log/2026-01-01.log"
chmod 600 "$D/headscale/noise_private.key" "$D"/ssh/* "$D"/wireguard/*
ln -s /etc/passwd "$D/headscale/link"
: > "$D/headscale/db.sqlite.lock"   # headscale 0.30 holds it while it runs
dev "headscale-os-backup /tmp/b.tar.gz" || die "no backup to test with"
B="$R/tmp/b.tar.gz"
tar -tzf "$B" | sed 's|/$||' | sort > "$W/list"
for f in headscale/db.sqlite headscale/config.yaml headscale/noise_private.key headscale/acme/vpn.example.com+rsa \
	"headscale/my files/extra records.json" etc/headscale-os.conf etc/config/system ssh/authorized_keys \
	ssh/dropbear_ed25519_host_key wireguard/private.key duid backup-info.txt; do
	check "contains $f" grep -qxF "$f" "$W/list"
done
check "no log or links" t '! grep -qE "^log|link|lost" "$W/list"'
check "no database lock file" t '! grep -q "db.sqlite.lock" "$W/list"'
check "backup-info.txt names the version" t 'tar -xOzf "$B" backup-info.txt | grep -q "^HEADSCALE_OS_VERSION=."'
check "readable by root only" [ "$(stat -c %a "$B")" = 600 ]

log "Backups in /data/backup"
count() { find "$D/backup" -name 'headscale-backup-*.tar.gz' | wc -l; }
auto() { sleep 1; dev "headscale-os-backup --auto"; }
auto || true; check "--auto writes the first one" [ "$(count)" = 1 ]
check "folder and files are readable by root only" [ "$(stat -c %a "$D/backup" "$D"/backup/*.tar.gz | xargs)" = "700 600" ]
auto || true; check "not if nothing changed" [ "$(count)" = 1 ]
echo '# changed' >> "$D/etc/headscale-os.conf"; auto || true; check "after a changed setting" [ "$(count)" = 2 ]
dev "sqlite3 /data/headscale/db.sqlite \"create table v(n)\""; auto || true; check "after a changed database" [ "$(count)" = 3 ]
first="$(find "$D/backup" -name '*.tar.gz' | sort | head -n 1)"
sleep 1; dev headscale-os-backup || true; check "the newest 3 are kept" t '[ "$(count)" = 3 ] && [ ! -e "$first" ]'
echo 'BACKUP_KEEP="1"' >> "$D/etc/headscale-os.conf"; auto || true; check "BACKUP_KEEP is used" [ "$(count)" = 1 ]
check "no older backups inside, nothing left behind" t '! tar -tzf "$D"/backup/*.tar.gz | grep -q "^backup/" && ! ls -d "$D"/backup/*.tmp'
cp "$(find "$D/backup" -name '*.tar.gz')" "$B"

log "Restore"
prep() { "$REPO_ROOT/scripts/prepare-data-disk.sh" --size 64M "$@" > "$W/out" 2>&1; }
img_get() { debugfs -R "cat $2" "$1" 2>/dev/null; }
prep --restore "$B" "$W/new.img" || cat "$W/out"
for f in headscale/config.yaml headscale/noise_private.key headscale/acme/vpn.example.com+rsa etc/headscale-os.conf \
	etc/config/system ssh/authorized_keys ssh/dropbear_ed25519_host_key wireguard/private.key duid; do
	check "restored: $f" t 'img_get "$W/new.img" "/$f" | cmp -s - "$D/$f"'
done
img_get "$W/new.img" /headscale/db.sqlite > "$R/tmp/restored.sqlite"
check "restored: database" [ "$(dev 'sqlite3 /tmp/restored.sqlite "select group_concat(n) from u"')" = alice,bob ]
echo "server_url: https://new.example.com" > "$W/config.yaml"
check "--config replaces the one from the backup" t 'prep --restore "$B" --config "$W/config.yaml" "$W/n2.img" && img_get "$W/n2.img" /headscale/config.yaml | grep -q new.example.com && img_get "$W/n2.img" /etc/headscale-os.conf | grep -q SSH_ENABLE'
refused() { rm -f "$W/bad.img"; ! prep --restore "$1" "$W/bad.img" && [ ! -e "$W/bad.img" ]; }
head -c $(($(stat -c %s "$B") / 2)) "$B" > "$W/cut.tar.gz"; check "a cut-off file is refused" refused "$W/cut.tar.gz"
V="$W/v"; mkdir "$V"; tar -xzf "$B" -C "$V"
pack() { tar -czf "$W/bad.tar.gz" -C "$V" "$@"; }
pack ssh; check "an archive without a database is refused" refused "$W/bad.tar.gz"
ln -s /etc "$V/headscale/evil"; pack headscale; check "an archive with a link is refused" refused "$W/bad.tar.gz"; rm "$V/headscale/evil"
mkdir "$V/usr"; pack headscale usr; check "an archive with other folders is refused" refused "$W/bad.tar.gz"
pack --transform 's|^ssh/|headscale/../../|' headscale ssh; check "an archive with .. is refused" refused "$W/bad.tar.gz"

echo
[ "$fails" -eq 0 ] || die "$fails check(s) failed"
log "All backup checks passed"
