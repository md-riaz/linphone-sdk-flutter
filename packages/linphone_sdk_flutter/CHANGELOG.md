## 5.5.49-rc.2

Pre-release candidate pinned to Liblinphone 5.5.49. No native code or API changes since rc.1.

- Add homepage, source repository and issue tracker links to the package metadata.
- Rewrite the README, softphone guide and API reference to match the implemented
  features, and state what has not been tested on each platform.
- Enclose single-statement conditionals in blocks. No behavior change.

## 5.5.49-rc.1

Pre-release candidate pinned to Liblinphone 5.5.49.

- Initial five-platform federated implementation.
- Add opt-in C bindings and typed Android Java SDK access pinned to 5.5.49.
- Add a common expert SDK opener that preserves each backend's native API.

- Add the capability-gated managed softphone facade: addressed calls, DTMF,
  DND, local conferences, WAV recording, routing, and blind/attended transfer.
- Ship typed call/conference/device IDs, event phase projections, a softphone
  example, and developer/agent documentation.
