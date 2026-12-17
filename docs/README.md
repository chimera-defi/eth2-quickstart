# Documentation Index

This directory contains all project documentation organized by category.

## Core Documentation
- **[README.md](../README.md)** - Main project overview and quickstart guide
- **[STATUS.md](STATUS.md)** - Concise current state, coverage, and open gaps/incomplete work
- **[PR_FOLLOWUPS.md](PR_FOLLOWUPS.md)** - Closed PR provenance: what was superseded vs what is still worth revisiting
- **[SCRIPTS.md](SCRIPTS.md)** - Detailed script reference and usage
- **[WORKFLOW.md](WORKFLOW.md)** - Setup workflow and process documentation
- **[GLOSSARY.md](GLOSSARY.md)** - Technical terminology and definitions

## Configuration & Architecture
- **[CONFIGURATION_GUIDE.md](CONFIGURATION_GUIDE.md)** - Configuration architecture and conventions
- **[COMMON_FUNCTIONS_REFERENCE.md](COMMON_FUNCTIONS_REFERENCE.md)** - Common functions library reference

## Development & Testing
- **[AGENT_SKILL_PLAN.md](AGENT_SKILL_PLAN.md)** - Plan for packaging repo workflows as an installable agent skill
- **[AGENT_SKILL_LISTING.md](AGENT_SKILL_LISTING.md)** - Marketing/listing copy for the agent skill
- **[../skills/eth2-quickstart/SKILL.md](../skills/eth2-quickstart/SKILL.md)** - Live local skill for repo-aware agent workflows
- **[CI_WORKFLOWS.md](CI_WORKFLOWS.md)** - CI path filtering (when each workflow runs)
- **[SHELL_SCRIPTING_BEST_PRACTICES_AND_LINTING_GUIDE.md](SHELL_SCRIPTING_BEST_PRACTICES_AND_LINTING_GUIDE.md)** - Shell scripting standards
- **[COMMIT_MESSAGES.md](COMMIT_MESSAGES.md)** - Commit message conventions
- **[DEVNET_MOCK_REHEARSAL.md](DEVNET_MOCK_REHEARSAL.md)** - Mock-only rehearsal of the validator credential/consolidation flow
- **[HOSTED_MCP_SCOPE.md](HOSTED_MCP_SCOPE.md)** - Scope for a hosted/remote MCP server (not built)
- **[agent-handoff.md](agent-handoff.md)** - Session continuity notes and follow-ups for the next agent

## Operations
- **[VALIDATOR_MANAGEMENT.md](VALIDATOR_MANAGEMENT.md)** - Validator inventory, exits, withdrawal changes, consolidation, and 0x02 compounding
- **[RPC_ENDPOINTS.md](RPC_ENDPOINTS.md)** - Mainnet RPC endpoints and how to run your own
- **[GETH_DISK_PRUNE.md](GETH_DISK_PRUNE.md)** - Reclaiming Geth freezer space with a disk prune

## Research & Bake-off
- **[HOW_WE_TESTED_WITH_CLAUDE.md](HOW_WE_TESTED_WITH_CLAUDE.md)** - How the client bake-off was run with Claude: agent orchestration, the harness, and the six-week campaign (23-day initial phase, then steady-state and restart-resume follow-ups)
- **[CLIENT_BAKEOFF_HARNESS.md](CLIENT_BAKEOFF_HARNESS.md)** - Function-level engineering reference for the bake-off harness: every script, function, flag, and data file
- **[CLIENT_BAKEOFF_BLOG.md](CLIENT_BAKEOFF_BLOG.md)** - Findings write-up: the fastest Ethereum client is one almost nobody runs
- **[CLIENT_BAKEOFF_RESULTS.md](CLIENT_BAKEOFF_RESULTS.md)** - Measured footprints, sync times, and verdicts (the of-record data)
- **[CLIENT_BAKEOFF_ISSUES_LOG.md](CLIENT_BAKEOFF_ISSUES_LOG.md)** - War stories: symptom → root cause → fix → takeaway for every issue hit
- **[CLIENT_BAKEOFF_BLOG_NOTES.md](CLIENT_BAKEOFF_BLOG_NOTES.md)** - Narrative framing notes behind the write-up
- **[blog/CLIENT_BAKEOFF_OPERATOR_GUIDE.md](blog/CLIENT_BAKEOFF_OPERATOR_GUIDE.md)** - Turning the findings into an operator's client decision

## Security
- **[SECURITY_GUIDE.md](SECURITY_GUIDE.md)** - Comprehensive security documentation
- **[SECURITY_STATUS.md](SECURITY_STATUS.md)** - Security status and improvement tasks
- **[STANDALONE_HARDENING.md](STANDALONE_HARDENING.md)** - Hardening an existing server without the full Phase 1 flow
- **[CVE_AUDIT_2026-11.md](CVE_AUDIT_2026-11.md)** - Server-setup CVE audit (2026-11-21)
- **[AUDIT_REVIEW_WORKFLOW.md](AUDIT_REVIEW_WORKFLOW.md)** - Repeatable audit and review process

## MEV Technologies
- **[MEV_GUIDE.md](MEV_GUIDE.md)** - Comprehensive MEV technologies guide (MEV Boost, Commit Boost, ETHGas)
- **[MEV_QUICK_REFERENCE.md](MEV_QUICK_REFERENCE.md)** - Quick reference for MEV commands and configuration

## Web Server Setup
- **[CADDY_INSTALLATION.md](CADDY_INSTALLATION.md)** - Caddy web server installation guide

## Front-End Development
- **[FRONTEND.md](FRONTEND.md)** - Canonical frontend guide (active)
- **[../frontend/README.md](../frontend/README.md)** - Frontend setup and local development commands
- **[BLOG_GUIDE.md](BLOG_GUIDE.md)** - Blog and bake-off deck presentation/editing guide
- **[GEO_AEO_DISCOVERABILITY_PLAN.md](GEO_AEO_DISCOVERABILITY_PLAN.md)** - GEO/AEO/SEO discoverability plan
- **[GEO_AEO_OFFSITE_CHECKLIST.md](GEO_AEO_OFFSITE_CHECKLIST.md)** - Off-site (auth-gated) discoverability checklist

## Quick Reference
- **[../.cursorrules](../.cursorrules)** - Agent rules and development guidelines
- **[../configs/AGENT_REFERENCE.md](../configs/AGENT_REFERENCE.md)** - Configuration agent reference

## Archive
Historical documentation that has served its purpose is preserved in [archive/](archive/),
including old frontend planning/prompt docs under `archive/frontend/` and one-off reports
under `archive/reports/`.
