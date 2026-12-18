#!/usr/bin/env bash
# Test of headscale's config and database handling in a built image, without booting it:
#   config-test.sh [target]      (in the build container, scripts/docker-build.sh --run)
# Runs the image's own headscale and init script (proot):
#   - the config template passes the image's headscale (0.30 checks every key strictly)
#   - the first start on a new data disk: the database is created by a local run of
#     headscale, and the policy imported into it with its comments
#   - the next start keeps the policy and imports nothing
. "$(dirname "$0")/image-env.sh"
trap 'rm -rf "$W"' EXIT
HS=/data/headscale
mkdir -p "$R$HS" "$R/t"
# the account the box creates at boot (uci-defaults)
grep -q '^headscale:' "$R/etc/group" || echo 'headscale:x:900:' >> "$R/etc/group"
grep -q '^headscale:' "$R/etc/passwd" || echo 'headscale:x:900:900:headscale:/var/run/headscale:/bin/false' >> "$R/etc/passwd"
dev() { "${PROOT[@]}" /usr/bin/env PATH=/usr/sbin:/usr/bin:/sbin:/bin TZ=UTC /bin/sh -c "$1"; }
# the init script's policy preparation, as at a start of headscale
prepare() { dev '. /etc/init.d/headscale; prepare_policy_db' > "$W/out" 2>&1; }
policy() { dev ". /lib/functions/headscale-os.sh; headscale --config $HS/config.yaml policy get \$HEADSCALE_OS_HS_OFFLINE 2>/dev/null"; }

log "Config"
sed 's/CHANGE-ME/test/g' "$R/etc/headscale/config.template.yaml" > "$R$HS/config.yaml"
check "the template passes headscale check config" dev "headscale check config $HS/config.yaml"
cp "$R$HS/config.yaml" "$R/t/bad.yaml"; echo 'disable_check_updates: true' >> "$R/t/bad.yaml"
check "a removed key is refused" t '! dev "headscale check config /t/bad.yaml"'

log "A new data disk"
printf '// config-test-comment\n{ "acls": [ { "action": "accept", "src": ["*"], "dst": ["*:*"] } ] }\n' > "$R$HS/policy.hujson"
check "first start: database created, policy imported" prepare
check "the policy is stored with its comments" t 'policy | grep -q config-test-comment'
check "policy.hujson is renamed to policy.hujson.imported" t '[ ! -e "$R$HS/policy.hujson" ] && [ -f "$R$HS/policy.hujson.imported" ]'
check "the next start keeps it" t 'prepare && policy | grep -q config-test-comment && ! grep -q imported "$W/out"'
check "the local run that made the database is gone" \
	t '! pgrep -f "bin/headscale serve" && [ ! -e "$STATE/headscale-db-prepare.sock" ]'

log "A new data disk without a policy file"
rm -rf "${R:?}$HS/db.sqlite"* "$R$HS/policy.hujson.imported"
check "first start: the built-in default policy imported" t 'prepare && policy | grep -q "\"acls\""'

echo
if [ "$fails" -gt 0 ]; then
	echo "--- last output:"; cat "$W/out"
	tail -n 20 "$STATE/headscale-db-prepare.log" 2>/dev/null
	die "$fails config check(s) failed"
fi
log "All config checks passed"
