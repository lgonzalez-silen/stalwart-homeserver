#!/usr/bin/python3 -I
# nv-report-check: mails when the DMARC or TLS reports other providers send about your domains show failures.
# Stalwart reads and stores the reports itself (those sent to postmaster@<domain>: point DMARC rua= and TLS-RPT
# there); this only looks at what it stored and speaks up when something failed:
#   - TLS (MTA-STS / TLS-RPT): a provider couldn't deliver to you securely (failed sessions, with the reason)
#   - DMARC: mail claiming to be from your domain failed both DKIM and SPF (spoofing, or a sender you forgot to set up,
#     e.g. a newsletter service). A DKIM signature failing alone is normal: e.g. Google can't check ed25519 keys.
# Each failing report is mailed once (state: /var/lib/nv-report-check/seen). Quiet otherwise.
# usage: nv-report-check          timer mode (weekly): mail only new failures
#        nv-report-check --show   print every stored report (Stalwart keeps them a while), mail nothing, remember nothing
import json, os, subprocess, sys

sys.path.insert(0, "/usr/local/lib/nv"); sys.path.append(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))  # repo copy last
from nvlib import jmap, ADMIN  # noqa: E402
STATE = "/var/lib/nv-report-check/seen"
SHOW = "--show" in sys.argv


def stored(kind):
    r = jmap([[f"x:{kind}/query", {"accountId": "b"}, "q"],
              [f"x:{kind}/get", {"accountId": "b", "#ids": {"resultOf": "q", "name": f"x:{kind}/query", "path": "/ids"}}, "g"]],
             using=ADMIN)
    return r[1][1]["list"]


def vals(m):   # Stalwart returns lists as {"0": ..., "1": ...}
    return list(m.values()) if isinstance(m, dict) else (m or [])


lines, failures = [], []   # failures: (report id, text)
for rep in stored("TlsExternalReport"):
    r = rep["report"]
    for p in vals(r.get("policies")):
        bad = p.get("totalFailedSessions") or 0
        text = (f"TLS  {r.get('dateRangeStart', '')[:10]}  {r.get('organizationName', '?')}: {p.get('policyDomain', '?')} "
                f"({p.get('policyType', '?')}) ok {p.get('totalSuccessfulSessions', 0)}, failed {bad}")
        if bad:
            why = sorted({f"{d.get('resultType', '?')} via {d.get('receivingMxHostname') or '?'} ({d.get('failedSessionCount', '?')})"
                          for d in vals(p.get("failureDetails"))})
            failures.append((rep["id"], text + "\n      " + "; ".join(why)))
        lines.append(text)
for rep in stored("DmarcExternalReport"):
    r = rep["report"]
    head = f"DMARC {r.get('dateRangeStart', '')[:10]}  {r.get('orgName', '?')}: {r.get('policyDomain', '?')}"
    ok = bad = 0
    detail = []
    for rec in vals(r.get("records")):
        n = rec.get("count", 0)
        if rec.get("evaluatedDkim") != "pass" and rec.get("evaluatedSpf") != "pass":
            bad += n
            detail.append(f"{n} from {rec.get('sourceIp', '?')} (From: {rec.get('headerFrom', '?')}, "
                          f"{rec.get('evaluatedDisposition', '?')})")
        else:
            ok += n
    text = f"{head} passed {ok}, failed {bad}"
    if bad:
        failures.append((rep["id"], text + "\n      " + "; ".join(detail)))
    lines.append(text)

if SHOW:
    print("\n".join(sorted(lines)) or "no stored reports")
    print(f"\n{len(failures)} with failures")
    sys.exit(0)

try:
    seen = set(open(STATE).read().split())
except OSError:
    seen = set()
new = [(i, t) for i, t in failures if i not in seen]
if new:
    body = ("Reports from other mail providers show failures:\n\n" + "\n\n".join(t for _, t in new) +
            "\n\nTLS failures: a provider couldn't reach your server securely (certificate, MTA-STS policy, or the MX "
            "names in it). DMARC failures: mail From your domain passed neither DKIM nor SPF: spoofing (already "
            "refused or junked if your DMARC policy says so), or a service sending as you that needs DKIM/SPF set up. "
            "All stored reports: nv-report-check --show\n")
    if subprocess.run(["/usr/local/sbin/nv-alert", f"report check: {len(new)} report(s) with failures"],
                      input=body.encode()).returncode == 0:   # remembered only once the mail went out
        os.makedirs(os.path.dirname(STATE), exist_ok=True)
        with open(STATE + ".tmp", "w") as f:
            f.write("\n".join(sorted(seen | {i for i, _ in new})) + "\n")
        os.replace(STATE + ".tmp", STATE)
    else:
        sys.exit("nv-alert failed")
