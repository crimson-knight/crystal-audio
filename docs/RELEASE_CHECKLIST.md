# Release checklist

1. Run the macOS workflow manually on the release commit
   (`gh workflow run specs.yml -R crimson-knight/crystal-audio --ref <release branch or commit's branch>`,
   or Actions > Specs > Run workflow) and wait for every macOS job to pass
   before tagging. Pull requests and default-branch pushes skip macOS until our
   own macOS test VMs take over.
2. Set `version:` in `shard.yml`, run `ruby scripts/version_references.rb write`,
   and merge that change.
3. Tag the release commit with the version from `shard.yml` and push the tag:

   ```sh
   git tag -a vX.Y.Z -m "crystal-audio vX.Y.Z" <full commit sha>
   git push origin vX.Y.Z
   ```
