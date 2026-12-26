# Security policy

## Reporting a vulnerability

Please don't open a public issue for security problems. Report them privately
through GitHub: open the repository's **Security** tab and choose **Report a
vulnerability**. Include the Voneko version, your macOS version, steps to
reproduce and what an attacker could do.

## Scope

Of particular interest:

- ways for another local account, a browser page or a LAN peer to reach the
  daemon's Unix socket (`~/Library/Application Support/Voneko/run/vonekod.sock`)
  or to act through it;
- ways to make the privileged helper (`voneko-netd`) accept a client that is
  not the signed Voneko app, or to make it change interfaces, routes or DNS
  beyond what Voneko needs;
- leaks of SMS contents, phone numbers, IMSI/ICCID values or call recordings
  outside the user's data directory;
- plugins or the export proxy exposing more than the settings describe.

Problems in upstream VoCat code that also affect VoCat should be reported to
[VoCat](https://github.com/MengMengCode/VoCat) as well.

Only the latest release is supported.
