# Vendored design skills

Third-party agent skills, copied here so every Claude Code session in this repo picks them up.
Each folder keeps its upstream MIT LICENSE. Two `name:` fields were changed so the two
"apple-design" skills don't collide; nothing else was edited apart from the one link noted below.

| Folder | Use it for | Upstream | Commit |
| --- | --- | --- | --- |
| `apple-design-hig/` | Design reviews against Apple's Human Interface Guidelines (accessibility, navigation, onboarding, in-app purchase, widgets, web views) | [dickwu/apple-design-skill](https://github.com/dickwu/apple-design-skill) | `f3379ac` |
| `swiftui-expert-skill/` | Writing and reviewing SwiftUI code (state, navigation, accessibility, Liquid Glass, iOS 27) | [AvdLee/SwiftUI-Agent-Skill](https://github.com/AvdLee/SwiftUI-Agent-Skill) | `62bd760` |
| `apple-fluid-web/` | Apple-style motion, materials and type for web UI | [emilkowalski/skills](https://github.com/emilkowalski/skills) `skills/apple-design` | `f2a50de` |

Changes from upstream:
- `apple-design-hig`: renamed from `apple-design`. Upstream's top-level docs, Cursor/Gemini files and marketing assets left out.
- `swiftui-expert-skill`: logo assets and the OpenAI agent config left out.
- `apple-fluid-web`: renamed from `apple-design`; a relative link to a sibling skill that isn't vendored now points upstream.

The guideline text in `apple-design-hig/references/hig/` is Apple's, reproduced by the upstream
project from the public HIG with a source link in each file; the MIT license does not cover it.

To update, re-copy from upstream (or run `node .claude/skills/apple-design-hig/scripts/pull-hig.mjs`
to refresh Apple's pages) and update the commit column.
