# Bugbot rules

Org-wide review invariants. Flag violations even on small diffs; prioritize the
security rules. Each rule is an "if ... then flag" condition.

## Security
- If a query in a multi-tenant service is not scoped to the authenticated
  org/customer id, or a route reads or mutates a resource by id without
  verifying it belongs to the caller, flag a cross-tenant / IDOR risk (high).
- If a SQL or D1 query interpolates request data into the query string instead
  of using bound parameters, flag SQL injection (high).
- If code makes an outbound HTTP request to a user-supplied URL without
  validating it against loopback, private, link-local, and cloud-metadata
  hosts, flag SSRF (CWE-918).
- If user-controlled text is written into a CSV or spreadsheet export without
  neutralizing a leading =, +, -, @, tab, or carriage return, flag formula
  injection (CWE-1236).
- If a diff hardcodes an API key, token, password, or secret instead of
  referencing an env var or a secrets file, flag it.
- If logs include secrets, tokens, full email addresses, or other PII, flag it.

## Correctness
- If a change can lose or silently truncate persisted data (partial writes,
  unbounded deletes, write-losing race conditions), flag it (high).
- If a backend behavioral change lands with no added or updated test, note it.

## Style
- If added code, comments, strings, or docs contain an em-dash or en-dash,
  flag it (this org prohibits them; a pre-commit hook enforces it).
