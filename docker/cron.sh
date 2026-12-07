#!/bin/sh
# Cron container: the VPS equivalent of the "crons" in vercel.json.
# Each job calls the app over the internal Docker network with
# "Authorization: Bearer $CRON_SECRET" (the routes refuse everything without it).
set -eu

if [ -z "${CRON_SECRET:-}" ]; then
  echo "CRON_SECRET is not set in .env: crons disabled." >&2
  exec sleep infinity
fi

apk add --no-cache curl tzdata > /dev/null

# Times are UTC, like Vercel Cron.
cat > /etc/crontabs/root <<'EOF'
15 3 * * * /usr/local/bin/hit tiktok-token-refresh
5 * * * *  /usr/local/bin/hit tiktok-stats
30 2 * * * /usr/local/bin/hit purge-images
EOF

cat > /usr/local/bin/hit <<'EOF'
#!/bin/sh
. /etc/cron.env
echo "$(date -u +%FT%TZ) cron $1"
curl -fsS --max-time 600 -H "Authorization: Bearer $CRON_SECRET" "http://app:3000/api/cron/$1" \
  || echo "$(date -u +%FT%TZ) cron $1 FAILED"
echo
EOF
chmod +x /usr/local/bin/hit

# crond does not pass the container environment to jobs.
printf 'export CRON_SECRET=%s\n' "'$CRON_SECRET'" > /etc/cron.env
chmod 600 /etc/cron.env

echo "Crons installed:"
cat /etc/crontabs/root
exec crond -f -l 8 -L /dev/stdout
