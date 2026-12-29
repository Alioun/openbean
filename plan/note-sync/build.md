# Note sync build

This file tracks the build of the [note sync spec](spec.md). The spec says what each slice does. This page says how slices are built and where they stand.

## Status

| Slice | State | Commit |
|---|---|---|
| Shared to-do types | Landed | `cf961b7`, `0e39cf6` |
| 0. Dictation out of note transcripts | Landed | `76eb227`, `8a9beb5` |
| 1. Stable conversations and to-dos | Landed | `3f54841` to `819c416` |
| 2. Labels | Landed | `d577f7d` to `38ba824` |
| 3. Markdown sections, as a library | Landed | `a81438d`, `dcf52c5` |
| 4. Vault writer | Landed | `3a74c64` to `255096d` |
| 5. Reading back | Building | |
| 6. Old notes | Waiting | |
| 7. Reminders | Waiting | |
| 8. People and projects | Waiting | |
| 9. Rules and routing | Waiting | |
| 10. Todoist | Waiting | |
| 11. Notion | Waiting | |
| 12. Rollups | Waiting | |
| 13. Library mirror | Waiting | |
| 14. iPhone writes notes | Waiting | |
| 15. Recorder mark, places and calendars | Waiting | |

## Rules for every slice

- Read the spec's opening rules, its data model and the slice's own section before writing code. A slice that finds the spec wrong changes the spec in the same commit and says so.
- One owner per piece of state. Logic that needs no app goes in `OpenBeanLibrary` or `OpenBeanVoice` as pure code with tests. The app layer in `App/Shared` stays thin.
- Tests use made-up conversations and temporary folders. No test, script or manual run touches a real OpenBean library, a real vault, a real task app account or the network.
- To see the app run, use the demo build described in [Developing OpenBean](../../docs/DEVELOPMENT.md). The dev and release builds connect to the recorder.
- `swift test`, `bin/build-app` and `bin/build-ios` pass. Run the tests with `SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=48`. Without that limit, hundreds of tests wait for file coordination at once and the run can hang. New text in the app has English and Chinese strings, added through `App/Scripts/update-strings.py`.
- `docs/GUIDE.md` describes what the user sees after the slice.
- Every sync feature stays off until the user turns it on.
- New files are commented in English. Existing files keep the language they use.

## Checks that need a person or an account

These stay open until they are done. A slice lands with the feature off and lists its check here.

| Slice | Check |
|---|---|
| 4 | A real iCloud Drive folder whose notes were removed from the Mac |
| 5 | Six edits by hand in Obsidian on a demo vault, including a tick in reading view |
| 7 | Whether the Mac and the iPhone see one Reminders item without duplicates |
| 10 | Whether a completion arrives in Todoist's delta, with a throwaway account |
| 11 | One run against a throwaway Notion database |
| 14 | Two real devices with one iCloud Drive vault |
| 15 | How late a place event arrives on a real iPhone |
