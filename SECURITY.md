# Security policy

## Supported versions

RBBB is pre-1.0. The `0.2.x` line on `main` is actively used in production for
live timed online auctions and receives security fixes. The published
`0.1.0.pre.3` prerelease is legacy and does not receive fixes.

## Reporting a vulnerability

Do not open a public issue for a suspected vulnerability. Use GitHub's private
vulnerability reporting feature on this repository's **Security** tab.

Include the affected component, reproduction steps, expected impact, and any
suggested mitigation. Do not include real bidder, auction, credential, or
payment data. Maintainers will acknowledge a report as soon as practical and
coordinate disclosure after a fix is available.

## Security model

The project's core trust boundaries include deterministic command ordering,
idempotency, authorization at the service boundary, immutable audit history,
transactional state changes, and prevention of private maximum-bid disclosure.
Designs that weaken those properties require explicit security review.
