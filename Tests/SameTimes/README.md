# Same times

The app and the server both turn BART's feed into times, each with code of its own. These files check that they agree. Two tests use them:

- `SameTimesTests` in Arrival-Recorder: `swift test --filter SameTimesTests`
- `SameTimesTests` in Arrival-IOS, with the rest of `ArrivalCoreTests`

| File | What it is |
|---|---|
| `feed.pb` | BART's feed at 10:31 on December 24, 2026 |
| `feed-changed.pb` | The same, with trains canceled, stops skipped or left out, and another platform. Edited by hand |
| `corrections.json` | Made-up corrections for a few trains, as the server gives them to the app |
| `schedule/` | The schedule of that day only |
| `*-answers.json` | What both have to come up with |

Not in here, because the two still differ:

- A canceled train that BART lists without any stops. The app knows about it, but the server doesn't if it never saw the train before.
- A canceled Antioch shuttle. The server knows about it and the app doesn't.

If one test fails, the app and the server went apart. If a change is meant to give other times, change both, then write new answers and look
at what is different:

    cd Arrival-Recorder
    RECORD_SAME_TIMES=1 swift test --filter SameTimesTests

The answers come from the server, so always run the app's test after that.
