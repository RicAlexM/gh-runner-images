# gh-runner-images

[![Images](https://github.com/RicAlexM/gh-runner-images/actions/workflows/images.yml/badge.svg)](https://github.com/RicAlexM/gh-runner-images/actions/workflows/images.yml)

Container images for **single-use, self-hosted GitHub Actions runners**, built
from GitHub's official [runner release](https://github.com/actions/runner/releases)
on Ubuntu and rebuilt automatically. Made for gh-runners, which runs one container per job
under systemd.

Each container registers one runner, takes one job, and exits. It brings its
own Docker daemon, so `docker build`, service containers and `container:` jobs
work and are wiped with the container. Jobs run as the non-root `runner` user
(uid 1001) with passwordless `sudo`. A command that needs root, such as
`apt-get install`, has to use `sudo`.

## Images

`ghcr.io/ricalexm/gh-runner-images:<tag>`, linux/amd64 and linux/arm64.
The registry namespace moved from `ghcr.io/aphelion-works/gh-runner-images`
to `ghcr.io/ricalexm/gh-runner-images`. The former tags are retained during
the migration. New packages start private in GHCR; once published, make the
package public and verify anonymous pulls of the Linux and macOS tags before
changing existing hosts. macOS tags must also be pushed to the new package
from a Mac or copied from the existing public package.

One tag is both architectures. A host pulls the image that matches its CPU:

| Tag | Contents |
|---|---|
| `ubuntu-24.04` | Ubuntu 24.04, the runner, Docker Engine (+ Compose, Buildx), git, curl, jq, zip/unzip, sudo |
| `ubuntu-24.04-tools` | the above plus common CI tools (below). **Recommended for gh-runners.** |
| `ubuntu-26.04` | as `ubuntu-24.04`, on Ubuntu 26.04 |

Tools in `-tools`: build-essential (gcc, g++, make), pkg-config and common dev
headers (OpenSSL, curl, libpq, libyaml, libffi, zlib), Python 3 with pip, venv
and pipx, Node.js (Ubuntu's), shellcheck, git-lfs, GitHub CLI, yq, zstd, bzip2,
rsync, wget, ssh, ping, dig, netcat.

Each Linux tag also exists pinned:

- `ubuntu-24.04-2.338.2`: moves only within that runner version
- `ubuntu-24.04-2.338.2-20261113`: never moves (the first successful publication on that date)

`ubuntu-24.04-tools` and `ubuntu-26.04` use the same two suffixes. There is
no `latest`: pick an Ubuntu release explicitly. New runs additionally publish
an immutable `<tag>-<runner-version>-<date>-<run-id>-<attempt>` tag. Per-architecture
staging tags move on builds and are for the publishing workflow. The macOS tag has no suffix.

### GitLab Linux instances

`ghcr.io/ricalexm/gh-runner-images:gitlab-linux` is the separate Linux
instance image for GitLab Runner's Docker Autoscaler. Its SSH user is
`gitlab-runner`, and its Docker daemon has an independent filesystem and
Unix socket. The Fleeting integration injects a fresh SSH authorized key
and SSH host key before boot. No GitLab Runner registration or authentication
token is passed to this instance. The job's containers are created by the
guest's own Docker daemon and removed with the instance.

This image requires a dedicated **Sysbox runtime** on the Linux host.
Docker's standard rootless DinD container requires privileged execution, so
it is unsuitable for this isolation model. Sysbox maps guest root to an
unprivileged user namespace on the host and supports nested Docker without
a privileged outer container or a host Docker socket. It is still a shared
kernel system container rather than a hardware virtual machine.

The Linux controller requires Docker Engine 28 or newer, Linux kernel
6.3 or newer, and Sysbox CE 0.7.2 or newer on supported Ubuntu/Debian amd64
or arm64 hosts with systemd and ID-mapped mount support. Sysbox 0.7.2 fixes
host-file and mount-isolation vulnerabilities. The official [installation
guide](https://github.com/nestybox/sysbox/blob/master/docs/user-guide/install-package.md)
and [release checksums](https://github.com/nestybox/sysbox/releases/tag/v0.7.2)
describe the host prerequisites. The host runtime must be installed and
verified separately. The controller creates a dedicated bridge per lease
and exposes SSH dynamically on host loopback only. It never falls back to
a privileged container if Sysbox or nested Docker cannot start.

`scripts/build.sh gitlab-linux` builds the image locally. On a compatible
Sysbox host, run `tests/test-image.sh gh-runner-images:gitlab-linux gitlab-linux`
to test nested Docker and authenticated SSH Unix socket forwarding. The
separate GitLab image workflow runs these checks on amd64 and arm64 before
publishing the tested manifests under the public tag. For an explicitly
authorized same-repository pull request labeled `gitlab-pilot`, the workflow
publishes a run-specific `gitlab-linux-pilot-<pr>-<run>-<attempt>` tag after
both architectures pass the same checks. Use the reported digest for live
pilot tests. Fork pull requests and unlabeled branches cannot publish, and
only main can promote the public `gitlab-linux` tag.

### macOS

macOS images are arm64 VMs, not containers. A Mac host pulls one with Lume
and clones it for each job. `scripts/build-macos-image.sh` builds them on an
Apple Silicon Mac and pushes them to this same registry. GitHub-hosted
runners cannot build them, and the daily workflow does not. The disk is not
stored in git.

| Tag | Guest |
|---|---|
| `macos-26` | macOS 26.6.2, Xcode 27.3 at `/Applications/Xcode.app`, the Actions runner, one job then shutdown. The published image still has the hand-installed Xcode 27.1 until it is rebuilt. |
| `macos-15` | macOS 15.6.1, Xcode 26.3 at `/Applications/Xcode.app`, the Actions runner, one job then shutdown. The same logged-in session as `macos-26`. Published without Xcode or that session until it is rebuilt. Xcode 27 requires macOS 26.6. |

A signing certificate is not in the image. A job imports one, as on
GitHub-hosted runners.

The guest user is `lume`, with passwordless sudo. The host passes the JIT
config in through Lume's shared folder, and the VM shuts down after the job.
The guest logs `lume` in at boot and starts the runner in that graphical
session, after `testmanagerd` is running, so UI tests can drive the screen.
XCTest can turn on UI automation without a password. Setup Assistant is
marked already seen for `lume` and for accounts created later, including
the keys `mbuseragent` uses to resume an unfinished setup and the per-host
`MiniBuddyLaunch` flag that otherwise relaunches it at login. A job keeps
closing it, including `SetupAssistantSpringboard`, if it opens again. An open Setup Assistant window keeps the
app under test in the background. The download
quarantine warning, software-update checks, and crash dialogs are off.
Gatekeeper's "Anywhere" switch is a System Settings confirmation on
macOS 15 and later, so the image does not call it. The screen does not
lock. The step it is on is
`guest-status`, next to the JIT config. The published images do this after
they are rebuilt.
Building `macos-15` needs a Mac that can boot macOS 15. `macos-26` needs a
Mac on macOS 26 or newer.

### Updates

[`images.yml`](.github/workflows/images.yml) runs daily at 01:17 UTC. It builds
each Linux image with the newest runner release, tests it, scans it, and
publishes it from main only if the tests pass. The per-architecture digest
and SBOM artifacts are retained for seven days so failed publication jobs can
be retried without rebuilding successful matrix jobs. Image layer caches are
not stored in Actions. macOS images are published separately,
from a Mac.
[`macos-runner.yml`](.github/workflows/macos-runner.yml) runs weekly and opens
an issue when `runner_version` in `scripts/build-macos-image.sh` is behind the
latest actions/runner release. That is the signal to rebuild the macOS images.

New runner releases are picked up the same day. Ubuntu and Docker packages are
refreshed weekly. On other days only the small runner layer can change, so hosts
that pull daily download little. GitHub stops sending jobs to runners more than
30 days behind its latest release, and the daily build keeps the images well
inside that.

## Using with gh-runners

In `/etc/gh-runners/runners.conf` on the host:

```bash
IMAGES="ghcr.io/ricalexm/gh-runner-images:ubuntu-24.04-tools"
```

Then refresh the image and restart the slots:

```bash
sudo gh-runners pull && sudo gh-runners apply
```

A restart kills jobs that are running, so check `sudo gh-runners github` for busy
runners first.

## Running it by hand

```bash
docker run --rm --privileged --mount type=volume,dst=/var/lib/docker \
  -e RUNNER_TOKEN=<registration token> -e ORG_NAME=Acme-Platform \
  -e EPHEMERAL=true -e DISABLE_AUTO_UPDATE=true -e START_DOCKER_SERVICE=true \
  ghcr.io/ricalexm/gh-runner-images:ubuntu-24.04-tools
```

Get a registration token from
`POST /orgs/{org}/actions/runners/registration-token`; it's valid for an hour.

| Variable | Meaning |
|---|---|
| `RUNNER_TOKEN` | registration token (required to register). Jobs never see it. Refused when `RUNNER_JITCONFIG` is set. |
| `RUNNER_SCOPE` | `org` or `repo` (default: `org` when `ORG_NAME` is set) |
| `ORG_NAME` / `REPO_URL` | where to register; `REPO_URL` is the full repo URL |
| `LABELS` | extra labels, comma separated |
| `RUNNER_GROUP` | runner group (default `Default`) |
| `RUNNER_NAME` | exact name; otherwise `RUNNER_NAME_PREFIX` (default: hostname) plus 13 random characters |
| `RANDOM_RUNNER_SUFFIX` | `false` to use the prefix as the name |
| `RUNNER_WORKDIR` | default `/_work/<runner name>` |
| `EPHEMERAL` | `true`: one job, then exit |
| `DISABLE_AUTO_UPDATE` | `true`: the runner doesn't update itself (the image is updated instead) |
| `NO_DEFAULT_LABELS` | `true`: no `self-hosted`, `Linux`, `X64` labels |
| `START_DOCKER_SERVICE` | `true`: start Docker for jobs (needs `--privileged`) |
| `GITHUB_HOST` | default `github.com` |
| `RUNNER_JITCONFIG` | When set, skip registration and run `run.sh --jitconfig`. Registration settings and `RUNNER_TOKEN`, `ACCESS_TOKEN`, and `APP_*` are refused (registration settings are part of the JIT config and are not accepted in JIT mode). `START_DOCKER_SERVICE=true` still starts Docker. The JIT config is removed from the environment before the runner starts. |

`ACCESS_TOKEN`, `APP_ID`, `APP_PRIVATE_KEY` and `APP_LOGIN` are refused.
Long-lived credentials stay on the host, and only a one-hour registration
token enters the container on the registration path. In JIT mode every `APP_*`
variable is refused, and the container receives only `RUNNER_JITCONFIG`. The
image never deregisters, because single-use runners are removed by GitHub.

Any command given after the image name runs as `runner` instead of registering,
which is useful for checking an image. When `RUNNER_JITCONFIG` is set, that
command is ignored and the runner starts with the JIT config:

```bash
docker run --rm --privileged -e START_DOCKER_SERVICE=true IMAGE docker info
```

## Verifying an image

Every published Linux image carries signed build-provenance and SBOM
attestations. The macOS VMs do not. Check a Linux image with:

```bash
gh attestation verify oci://ghcr.io/ricalexm/gh-runner-images:ubuntu-24.04-tools \
  --owner RicAlexM
```

## Security

- **Downloads are checked:**
  - The runner and yq are checked against the SHA-256 digests GitHub publishes for
    each release asset.
  - Docker's apt key is checked by fingerprint, and the GitHub CLI keyring by its
    published SHA-256.
  - CI tools are pinned with checksums, and every GitHub Action is pinned to a
    commit SHA.
- **Scanning:** findings appear under *Security → Code scanning*.
  - Trivy scans each Linux image.
  - CodeQL analyses the workflows.
  - Dependency review checks pull requests.
- **Where CI runs:** CI runs on GitHub's own runners, never on the runners that
  use these images. Workflows from outside contributors need approval before
  they run.
- **Reporting:** see [SECURITY.md](SECURITY.md) to report a vulnerability.

### GitLab CI macOS guest variants

The opt-in `macos-15-gitlab` and `macos-26-gitlab` templates are for the
GitLab Instance executor. Build on the Apple Silicon Mac with Lume and Xcode
archives available, just like the GitHub guest images:

```bash
scripts/build-macos-image.sh macos-26-gitlab
scripts/build-macos-image.sh macos-15-gitlab
```

They include the pinned GitLab Runner v19.7.0 binary for in-guest cache and
artifact helper operations. The controller runs the GitLab manager separately.
For a self-managed GitLab instance requiring a different compatible helper,
set both `GH_RUNNERS_GITLAB_RUNNER_VERSION` and
`GH_RUNNERS_GITLAB_RUNNER_SHA256` to its release version and published checksum.

If the Mac already retains its original, stopped macOS build VM, reuse it to
avoid rebuilding macOS and copying/expanding another Xcode archive:

```bash
GH_RUNNERS_MACOS_BASE_VM=macos-26-build-20260101T010101-1234 \
  scripts/build-macos-image.sh macos-26-gitlab
```

Replace the example with the actual stopped `macos-26-build-*` name (or the
matching `macos-15-build-*` source for `macos-15-gitlab`). The source must be
an original sealed GitHub image build VM that has never registered or run a
job, and it must accept its original build SSH password. The builder clones
it, preserves its machine identifier, verifies the exact pinned macOS and
Xcode builds, and rejects registration, credentials, or workspace artifacts
before removing the GitHub launch agent and runner from the clone. The
original VM remains untouched. If the source fails validation, use the
normal fresh GitLab image build instead.

These variants have their own Aqua startup agent and a key-only SSH daemon on
TCP port 2222. The default macOS remote-login service is disabled when the
image is sealed. The controller supplies fresh per-instance SSH keys through
an isolated read-only Lume bootstrap share. No GitLab manager registration,
API token, or reusable SSH credentials are baked into the image. A live Mac
pilot is needed to validate graphical XCTest through the Instance executor.

## Development

Building needs Docker. Testing also needs network access, to pull busybox for
the Docker-in-Docker check, but no GitHub access: the runner's `config.sh` and
`run.sh` are replaced by stand-ins.

```bash
scripts/build.sh ubuntu-24.04-tools        # builds gh-runner-images:ubuntu-24.04-tools
scripts/build.sh ubuntu-24.04-tools --platform linux/arm64
tests/test-image.sh gh-runner-images:ubuntu-24.04-tools tools
```

Lint, as CI does:

```bash
shellcheck -S style scripts/*.sh tests/*.sh tests/fake-runner/*.sh rootfs/usr/local/bin/entrypoint.sh .github/scripts/*.sh macos/*.sh
tests/check-macos-runner.sh
tests/check-macos-xcode.sh
tests/check-macos-guest.sh
tests/check-macos-publish.sh
```

```bash
docker run --rm -i -v "$PWD/.hadolint.yaml:/.config/hadolint.yaml:ro" hadolint/hadolint:v2.15.1 hadolint - < Dockerfile
```

```bash
docker run --rm -v "$PWD:/repo" -w /repo rhysd/actionlint:1.7.12
```

A macOS build is `scripts/build-macos-image.sh macos-26` or `macos-15`. The
script installs the OS, the Actions runner, passwordless sudo, and Xcode.
It creates a fresh build VM and leaves any existing guest/template in place.
Before pushing, it checks the installed OS build, Xcode version and build,
and runner version. The build VM remains on disk for inspection and can be
removed by its printed name after publication.
`macos-15` gets Xcode 26.3, the newest release that runs on macOS 15.6.1.
`macos-26` gets Xcode 27.3, which requires macOS 26.6.

When building on a production Mac with the local image recovery commands
installed and the image configured, opt into verified local import:

```bash
GH_RUNNERS_IMPORT_LOCAL=1 scripts/build-macos-image.sh macos-26
```

The builder holds the current local template just before publication, then
calls the controller to verify the fresh local VM against the public OCI
manifest and promote its clone. This avoids downloading the published disk.
If publication or import fails, the previous template stays held. After
successful publication, retry `sudo gh-runners image import <image> <build-vm>`
with the printed VM name, or use `sudo gh-runners image resume <image>` to
allow ordinary registry refreshes again.
