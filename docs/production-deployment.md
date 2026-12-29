# Database production deployment

CI validates Compose, shell scripts and the backup/restore test on each pull request and push. The production deployment is separate and runs only from a reviewed main-branch manual workflow dispatch with `deploy: true`.

The previous deployment failed because its hardcoded checkout directory did not exist. Do **not** substitute the Pay, Exchange or any other service's database. The reported VPS inventory does not establish that the standalone database platform is provisioned.

Before enabling deployment:

1. Verify the separately provisioned checkout at `/opt/oenexa/services/oenexa-database` belongs to this repository, is clean, and is managed as Compose project `oenexa-database`. The postgres and redis services must already be running. Do not initialize databases through this workflow.
2. Configure a protected GitHub `production` environment with required reviewers and restrict deployment to main. Set environment variable `DATABASE_DEPLOY_DIR` to the verified dedicated checkout.
3. Set `SERVER_HOST`, `SERVER_USER`, `VPS_SSH_KEY`, and `SERVER_SSH_FINGERPRINT` as production environment secrets. Verify the host fingerprint independently and authorize the corresponding deployment public key for the dedicated operator account. Never commit or print the private key.
4. Verify network, persistent volumes, backups, restore drill and the rollback plan before approving deployment. Check the reviewed main commit remains current.
5. Dispatch the workflow from main with `deploy: true`, review the deployment approval, and check container health. Failure must be investigated, not suppressed.

This workflow deliberately fails if the verified deployment prerequisites are absent. It does not provision infrastructure or confirm VPS credentials. CI success alone is not a production deployment attestation.
