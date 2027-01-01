# Rules for agents working in this repository

## Security by design

1. **Least privilege, both ways.** Limit what a caller can request, and what the result can do.
2. **Nothing privileged runs code a less privileged party can change.**
3. **Safe by default.** A helper or template gives the narrow permission unless told otherwise.
4. **Strict input.** Accept listed words and patterns. Request text never reaches a shell.
5. **Verify the effect,** and test that the refused cases are refused.
6. **Visible.** Log every privileged action and alert on refusals.
7. **Reversible.** Record the old state before changing access, and list what depends on it.
8. **Exceptions are written down,** with a reason (`configs/security-exceptions.conf`).
9. **Findings become tracked issues** with success criteria, not only notes.

Before adding an account, key, secret, port, mount, scheduled job or dependency, answer:

- Who can call it, and with which credential?
- What is the most it can do if that credential is stolen?
- Which code and configuration does it run, and who can write them?
- What does it expose on the network, in output and in logs?
- How is misuse seen, and how is it revoked?
- Which test shows the refused cases are refused?

## Working here

- This repository is mirrored publicly. Personal apps, jobs and server details go under `private/` only.
- Before committing, run `make quality` and `make mirror-check`.
