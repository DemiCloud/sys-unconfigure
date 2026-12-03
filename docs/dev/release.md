# Release process

How releases are cut.

Only commit or tag when explicitly asked. There is no build/version-bump
step — `git tag` the script's committed state directly.

Never `git push` (commits or tags) unless explicitly asked.
