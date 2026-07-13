# Contributing

Thanks for improving `zhixia-banlv`.

## Rules

- Keep secrets out of source control.
- Keep iOS cloud-provider calls behind a server proxy.
- Keep mock mode runnable without external credentials.
- Keep changes scoped and explain user-facing behavior changes.
- Run a local build before submitting a pull request when possible.

## Suggested Checks

```bash
rg -n "API_KEY|SECRET|TOKEN|AccessKey|Bearer|password|\\.env" .
xcodebuild -project NativeIOS/ZhiXiaCompanion/ZhiXiaCompanion.xcodeproj -scheme ZhiXiaCompanion -configuration Debug build
```

