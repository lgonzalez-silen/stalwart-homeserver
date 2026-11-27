#!/bin/bash
# recipe/05-stalwart-settings.sh — Stalwart settings that live in its database (not in files)
# Run from your computer:  ./nv run recipe/05-stalwart-settings.sh        (NV_SHOW=1 ./nv run ... : read-only check)
# Runs on the server against the admin API on http://127.0.0.1:8080 with the API key in
# /root/.secrets/laptop-api.key (an admin API key restricted to 127.0.0.1/::1, made by recipe/03). Password auth
# stops working once the admin account has TOTP, hence the key.
# In render mode the JSON it would send goes to <dir>/jmap.log.
# Also (tools/ops/stalwart-network.py): the certbot TLS certificate, listeners, allowed IPs, log format, and on a first build the cutover from
# Stalwart's own 443 to nginx (see recipe/04's header). NV_SHOW=1 prints what it would change.
# Settings: mail.mx_hosts (every MX name your domains use; listed in the MTA-STS policy).
#           mail.mta_sts_mode (optional, default testing): enforce once a couple of weeks of TLS reports show no
#           failures (then senders refuse to deliver to you without valid TLS); change each domain's _mta-sts id with it.
#           Stalwart serves a changed mode only after a restart (systemctl restart stalwart; the nightly backup restarts it).
#           mail.max_message_mb (largest message accepted, default 25 like Gmail; Stalwart's default is 100).
#           Large files belong in shared links: on a personal server every big message is a real share of the disk.
#           mail.pyzor (optional, default false): ask public.pyzor.org about each incoming message (see below).
#           mail.spam_reject_score (optional, default off): refuse mail scoring this much or more during delivery,
#           so it never reaches Junk. The sender gets a bounce, so a real sender learns it didn't arrive (discard is
#           silent: not used here). Find your own level first: watch your Junk scores for a few weeks (each message's
#           X-Spam-Score header) and pick a number well above the highest score of anything you wanted.
#
# What this setup changes from Stalwart's defaults, and where (WebUI names, to check or redo by hand). Each run sets
# them again, so a WebUI change to one of these is undone by the next run: change it here or in site.json instead.
#   - First setup (recipe/03): default domain, ACME off, DKIM keys on, manual DNS; admin account; the API key
#   - TLS › Certificates: File /etc/stalwart/tls/fullchain.pem + privkey.pem
#   - Listeners: smtp 25, submissions 465 (implicit), submission 587 (STARTTLS), imaps 993,
#     sieve 127.0.0.1:4190 only (Roundcube's filters); http 127.0.0.1:8080 only; https 443 deleted;
#     pop3s 995 deleted unless someone uses POP3
#   - HTTP Server › Proxy: Client IP source = X-Forwarded-For, hops 1
#   - Allowed IPs (auto-ban exemptions): 127.0.0.1, ::1 and the server's own IPv4 + IPv6 (Roundcube's SMTP comes
#     from the server's public address, so failed webmail sends must not ban the server itself)
#   - Telemetry › file tracer: ansi off (otherwise the logs are full of color codes)
#   - Domains › DKIM: management Manual (the default rotates keys every 90 days under selectors your DNS lacks)
#   - Spam filter › Pyzor: only with mail.pyzor = true in site.json (Stalwart's default is off, and so is this
#     setup's). On, it sends a fingerprint (a hash, not the content) of each incoming message to public.pyzor.org to
#     ask whether others reported it as spam; a hit adds 3.5 points (spam is 7).
#   - Spam filter › Scores: reject score from mail.spam_reject_score (off unless set)
#   - Security: auto-ban after 30 failed logins a day (default 100), bans expire; Message-ID/Date added when missing
#     on every port; message size limit; MTA-STS policy lists every MX, mode from site.json; outgoing DMARC/TLS reports off (see below)
#   - Admin account: TOTP two-factor, by hand (recipe/03-stalwart-admin.md)

KEYFILE=/root/.secrets/laptop-api.key
RESP=/tmp/nv-05-render.$$; live && RESP=$(mktemp)   # the settings request's answer (a private temp file on the server)
J() {   # J <json>: one JMAP request to the admin API
  if live; then
    # the key goes to curl as a header file, never on its command line (visible to every local user in ps)
    curl -sf -H @<(printf 'Authorization: Bearer %s\n' "$(<$KEYFILE)") -H "Content-Type: application/json" \
      http://127.0.0.1:8080/jmap/ --data-binary "$1"
  else
    printf '%s\n' "$1" >> "$NV_RENDER/jmap.log"
  fi
}
live && { [ -s $KEYFILE ] || { echo "missing $KEYFILE (see header)"; exit 1; }; }
DAY=86400000
MAXMSG=$(( ${NV_MAIL_MAX_MESSAGE_MB:-25} * 1048576 ))
PYZOR=false; [ "${NV_MAIL_PYZOR:-}" = yes ] && PYZOR=true
STS=${NV_MAIL_MTA_STS_MODE:-testing}
case $STS in testing|enforce|none) ;; *) echo "mail.mta_sts_mode must be testing, enforce or none"; exit 1;; esac
REJ=${NV_MAIL_SPAM_REJECT_SCORE:-0}   # 0 = off (Stalwart's default)
[[ $REJ =~ ^[0-9]+(\.[0-9]+)?$ ]] || { echo "mail.spam_reject_score must be a number (e.g. 15)"; exit 1; }
MX_JSON=""; for h in ${NV_MAIL_MX_HOSTS:?set mail.mx_hosts in site.json}; do MX_JSON+="${MX_JSON:+,}\"$h\":true"; done

if [ "${NV_SHOW:-}" != 1 ]; then
  # Bans expire (empty period = permanent in 1.0.1); auth threshold 30/day (default 100)
  # Message-ID/Date: add when missing on every port (default only 25). Message size limit from site.json. MTA-STS: the policy must list every MX
  # name the domains use (default lists only the server hostname).
  # Outgoing DMARC aggregate + failure + TLS reports to OTHER domains: off (default daily: dozens a day of courtesy
  # mail, some bouncing, and failure reports go mostly to spammers' addresses). Reports ABOUT your domains still
  # arrive. Re-enable: "daily". These report settings take effect at the next Stalwart restart, not when saved.
  J "{\"using\":[\"urn:ietf:params:jmap:core\"],\"methodCalls\":[
    [\"x:Security/set\",{\"accountId\":\"b\",\"update\":{\"singleton\":{
      \"authBanRate\":{\"count\":30,\"period\":$DAY},\"authBanPeriod\":$DAY,
      \"abuseBanPeriod\":$DAY,\"loiterBanPeriod\":$DAY,\"scanBanPeriod\":$((DAY*7))}}},\"s\"],
    [\"x:SpamPyzor/set\",{\"accountId\":\"b\",\"update\":{\"singleton\":{\"enable\":$PYZOR}}},\"p\"],
    [\"x:SpamSettings/set\",{\"accountId\":\"b\",\"update\":{\"singleton\":{\"scoreReject\":$REJ}}},\"j\"],
    [\"x:MtaStageData/set\",{\"accountId\":\"b\",\"update\":{\"singleton\":{
      \"addMessageIdHeader\":{\"match\":{},\"else\":\"true\"},\"addDateHeader\":{\"match\":{},\"else\":\"true\"},
      \"maxMessageSize\":{\"match\":{},\"else\":\"$MAXMSG\"}}}},\"d\"],
    [\"x:MtaSts/set\",{\"accountId\":\"b\",\"update\":{\"singleton\":{
      \"mode\":\"$STS\",\"mxHosts\":{$MX_JSON}}}},\"m\"],
    [\"x:DmarcReportSettings/set\",{\"accountId\":\"b\",\"update\":{\"singleton\":{
      \"aggregateSendFrequency\":{\"match\":{},\"else\":\"disable\"},
      \"failureSendFrequency\":{\"match\":{},\"else\":\"disable\"}}}},\"r\"],
    [\"x:TlsReportSettings/set\",{\"accountId\":\"b\",\"update\":{\"singleton\":{
      \"sendFrequency\":{\"match\":{},\"else\":\"disable\"}}}},\"t\"]]}" \
    > "$RESP" || { echo "settings request failed (HTTP error)"; exit 1; }
  if live; then
    jq -c '.methodResponses[] | [.[0], (.[1].updated // .[1].notUpdated)]' "$RESP"
    # a setting Stalwart rejected (renamed field after an upgrade, bad value) must not look like success
    bad=$(jq '[.methodResponses[] | select(.[0] == "error" or (.[1].notUpdated // {} | length) > 0)] | length' "$RESP")
    rm -f "$RESP"
    [ "$bad" = 0 ] || { echo "Stalwart REJECTED $bad of the settings above: nothing else is wrong, but fix these"; exit 1; }
  fi
fi

echo "== listeners, allowed IPs, log format (+ the cutover to nginx, on a first build)"
# The cutover hands 443 from Stalwart to nginx. It runs only while nginx isn't running yet (first build, after
# recipe/04 has installed and tested it): http -> 127.0.0.1:8080, X-Forwarded-For, Stalwart's 443 removed, restart,
# nginx started, then the admin console is checked through nginx. On a running server none of that happens.
CUT=no
if live && ! systemctl is-active --quiet nginx; then
  [ -f /etc/nginx/conf.d/10-$NV_SERVER_HOSTNAME.conf ] || { echo "run recipe/04-nginx.sh first (installs nginx)"; exit 1; }
  CUT=yes
fi
if live; then
  repo_file tools/ops/stalwart-network.py | python3 -I - "$CUT" "${NV_SHOW:-}" || exit 1
fi
if [ "$CUT" = yes ] && [ "${NV_SHOW:-}" != 1 ]; then
  echo "== cutover: restart Stalwart (listener changes apply now), start nginx"
  systemctl restart stalwart
  for i in $(seq 30); do ss -tlnH | grep -q '127.0.0.1:8080 ' && break; sleep 1; done
  systemctl enable --now nginx
  # through the public address, like any visitor (via 127.0.0.1 Stalwart rejects the forwarded 127.0.0.1 with a 400)
  code=$(curl -s -o /dev/null -w '%{http_code}' --resolve $NV_SERVER_HOSTNAME:443:$NV_SERVER_IPV4 https://$NV_SERVER_HOSTNAME/admin)
  case $code in
    200|302) echo "admin console through nginx: HTTP $code (OK): sign in at https://$NV_SERVER_HOSTNAME/admin" ;;
    *) echo "admin console through nginx answered HTTP $code: check 'systemctl status nginx stalwart' (Stalwart keeps"
       echo "running; mail is unaffected)"; exit 1 ;;
  esac
fi

J '{"using":["urn:ietf:params:jmap:core"],"methodCalls":[
  ["x:Security/get",{"accountId":"b","ids":["singleton"]},"a"],
  ["x:SpamPyzor/get",{"accountId":"b","ids":["singleton"]},"b"],
  ["x:AllowedIp/get",{"accountId":"b","ids":null},"c"],
  ["x:SpamSettings/get",{"accountId":"b","ids":["singleton"]},"d"]]}' \
  | jq -c '(.methodResponses[0][1].list[0] | del(.scanBanPaths)),
           (.methodResponses[1][1].list[0] | {pyzor: .enable}),
           (.methodResponses[2][1].list | map(.address) | {allowedIps: .}),
           (.methodResponses[3][1].list[0] | {scoreSpam, scoreReject, scoreDiscard})'
