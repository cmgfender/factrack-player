# Translated subtitles and trivia timing

The player used the last caption as a speed measurement when dialogue text could not be matched. The last caption can belong to the credits. On one film this delayed an early note by almost 54 seconds. One or two names that survived translation could also make other scenes look missing.

The local fitting path now requires agreement across distinct subtitle boundaries and several scenes before converting speed. Sparse, duplicated, partial and ambiguous cue sets keep the original timing. A second fit after merging reads the rescaled dialogue anchors. Server timing evidence is separate from the dialogue match count.

TranslatedClockTests exercises normal playback, both PAL conversions, repeat fitting, name collisions, missing evidence and decoding a server result. The CI workflow runs these alongside the shared conformance vectors and the macOS and tvOS builds.
