## Summary

<!-- Briefly describe what this PR changes and why. -->

## Type of Change

- [ ] Bug fix
- [ ] New feature
- [ ] Ruleset addition / update (`builtin-ruleset.json`)
- [ ] Security / redaction improvement
- [ ] Documentation / CI / Maintenance

## Checklist

- [ ] Followed Swift 6 strict concurrency (`Sendable`, `@MainActor`, no `[String: Any]` across actors)
- [ ] Confirmed no secrets, tokens, or personal local paths (`/Users/...`) were introduced
- [ ] Added or updated tests in `Tests/AIEnvCoreTests/` (hermetic temp directories only)
- [ ] Verified `swift test` passes with 0 failures
- [ ] Verified `./scripts/run.sh --no-open` builds and packages `AIEnv.app` cleanly
