# Liblinphone Flutter platform interface

Native adapter authors depend on this package and implement the shared
channel contract. Flutter app authors use `linphone_sdk_flutter`.

Channels: `linphone_sdk_flutter/methods`, `linphone_sdk_flutter/events`.
An event is `{kind: registration|call, state: <native enum name>}`.
Platform methods execute on the owning UI thread and never send credentials
in event data or exception details. Only permission requests return a value
(bool); other commands return null on acceptance and report SIP results as events.
