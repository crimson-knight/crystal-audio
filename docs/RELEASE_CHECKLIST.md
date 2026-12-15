# Release checklist

Pull requests and default-branch pushes skip macOS until our own macOS test
VMs take over, so macOS runs on the release commit itself before it is tagged.
Release from a `release/X.Y.Z` branch, so a merge to `main` during the macOS
run cannot start a new commit under it.

1. Commit the version edit on a release branch:

   ```sh
   git switch -c release/X.Y.Z origin/main
   # set `version: X.Y.Z` in shard.yml, then:
   ruby scripts/version_references.rb write
   git commit -am "Release X.Y.Z"
   git push origin release/X.Y.Z
   ```

2. Run the macOS workflow on that exact commit
   (`gh workflow run specs.yml -R crimson-knight/crystal-audio --ref release/X.Y.Z`,
   or Actions > Specs > Run workflow; the push in step 1 also starts it) and
   wait for every macOS job to pass before tagging. Confirm the green run is on
   the commit you will tag:

   ```sh
   git rev-parse origin/release/X.Y.Z
   gh run list -R crimson-knight/crystal-audio --workflow specs.yml --branch release/X.Y.Z --json headSha,event,conclusion
   ```

   If the branch gets another commit, run it again on the new head.

3. Tag only that commit and push the tag:

   ```sh
   git tag -a vX.Y.Z -m "crystal-audio vX.Y.Z" <the headSha of the green run>
   git show vX.Y.Z:shard.yml | grep '^version: X.Y.Z$'
   git push origin vX.Y.Z
   ```

4. Merge `release/X.Y.Z` into `main` through a pull request.
