# Launch plan

We ship the first build to twenty people on Monday, then wait **five days** for their notes.

## Steps

- Write the release notes
- Build, sign and notarize the app
- [x] Send the link to the testers
- Collect the crash reports each evening

| Step | Owner | When |
|---|---|---|
| Build | Clément | Monday |
| Notes | Agent | Wednesday |

```sh
./build.sh --release dist
./release-check.sh
```

Questions go to the shared channel.
