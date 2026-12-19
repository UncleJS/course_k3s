# What's Next
> [↑ Course Index](README.md)

[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](LICENSE.md)

This file tracks planned additions and improvements to the course.

## Table of Contents

- [Roadmap](#roadmap)

## Roadmap

- More end-to-end labs in the style of [Module 19](19_end_to_end_lab/01_lab_overview.md): a stateful app (StatefulSet database, CronJob backups, Velero restore drill), and a multi-node variant with node drain under load and a PodDisruptionBudget
- Storage failure modes: Longhorn restore drills from the S3 backup target, replica rebuilds, and node loss (the S3 backup target itself is covered in [05/03](05_storage/03_longhorn_setup.md))
- Security: audit log analysis and a small library of Kyverno policies beyond Pod Security (PSA profiles are covered in [09/03](09_security/03_pod_security_standards.md))
- An "operations" module: SLOs, capacity planning, runbooks and on-call checklists, reusing the runbook template from [13/03](13_backup_and_dr/03_cluster_restore.md) and the control-plane alerts from [10/03](10_monitoring/03_alerting.md)
- Upgrades at scale: rollout strategies for many clusters with the System Upgrade Controller and Fleet (single-cluster Plans are covered in [14/01](14_maintenance/01_upgrading_k3s.md))

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](README.md)

---

*Licensed under [CC BY-NC-SA 4.0](LICENSE.md) · © 2026 UncleJS*
