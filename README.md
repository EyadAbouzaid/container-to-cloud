# atomity-devops-challenge

My working copy of the two-part take-home from
[atomityhq/devops-challenge](https://github.com/atomityhq/devops-challenge), with both
parts solved:

- [`intern-task-app/`](intern-task-app/): containerise a tiny Python service and deploy it
  to Kubernetes.
- [`intern-task-terraform/`](intern-task-terraform/): a Terraform module that provisions an
  EC2 instance and bootstraps it, entirely through `user_data`, to run that same app.

Part 2 builds on part 1: the instance builds part 1's Dockerfile against part 1's `app.py`,
not a stand-in service.

```
.
├── intern-task-app/
│   ├── app/app.py              # given, unchanged
│   ├── Dockerfile              # added
│   ├── .dockerignore           # added
│   └── k8s/
│       ├── deployment.yaml     # added
│       └── service.yaml        # added
├── intern-task-terraform/
│   ├── README.md               # given, unchanged
│   └── terraform/              # added
│       ├── versions.tf
│       ├── providers.tf
│       ├── variables.tf
│       ├── main.tf
│       ├── outputs.tf
│       ├── templates/user_data.sh.tpl
│       └── terraform.tfvars.example
└── .github/workflows/
    ├── intern-task-app-ci.yml          # given, unchanged
    └── intern-task-terraform-ci.yml    # fixed
```

---

## Part 1: intern-task-app

### The port contract

`app.py` listens on `PORT`, defaulting to 5000. I pinned 5000 explicitly instead of leaning on
the default, and every layer repeats that number on purpose:

| Layer | Value |
| --- | --- |
| Dockerfile `ENV PORT` / `EXPOSE` | 5000 |
| Deployment `containerPort` (named `http`) and both probes | 5000 |
| Service `port` / `targetPort` | `80` / `http` (resolves to 5000) |
| Terraform `app_port` (SG rule, `docker run -p`, outputs) | 5000 |

### Dockerfile

- **`python:3.12-slim`, two stages.** The app is stdlib-only, so there is nothing to install.
  The build stage still does something useful: it byte-compiles `app.py`, so a syntax error
  fails `docker build` instead of producing an image that crash-loops in the cluster.
- **Non-root.** A fixed `uid/gid 10001` user, which the pod `securityContext` pins to the same
  numbers. Fixed ids, not a name, because the kubelet checks numbers.
- **No curl in the image.** `python:slim` has no curl or wget, so the `HEALTHCHECK` uses
  `urllib` from the stdlib and hits the same `/healthz` the probes use.
- `PYTHONUNBUFFERED=1` so the app's single startup log line actually appears in
  `kubectl logs` straight away.

I did not use alpine (musl, and it buys nothing for a stdlib app) or distroless (a healthcheck
and a shell are genuinely useful here).

### Kubernetes

- `imagePullPolicy: IfNotPresent`, because the image only ever exists on the node after
  `docker build` + `kind load`. `Always` would fail against a registry that does not exist;
  `Never` would turn a genuinely missing image into `ErrImageNeverPull` with no clue.
- **Readiness** gates Service traffic from the first seconds; **liveness** restarts a wedged
  process but starts at 10s so a slow first boot is not killed. Both hit `/healthz`, which is
  the endpoint the app exists to expose for this purpose.
- Resource requests/limits (`50m/32Mi` requests, `200m/64Mi` limits), `readOnlyRootFilesystem`
  with `allowPrivilegeEscalation: false` and all capabilities dropped. The app writes nothing,
  so a read-only root is free.
- Service is `ClusterIP`: the task's own verification uses `kubectl port-forward`, so nothing
  needs to be exposed on the host.

```bash
cd intern-task-app
docker build -t intern-task-app:local .
kind create cluster --name intern-task
kind load docker-image intern-task-app:local --name intern-task
kubectl apply -f k8s/
kubectl rollout status deployment/intern-task-app --timeout=60s
kubectl port-forward svc/intern-task-app 8080:80 &
curl -sf localhost:8080/healthz   # ok
curl -sf localhost:8080/          # hello from intern-task
```

---

## Part 2: intern-task-terraform

### Files

| File | What it holds |
| --- | --- |
| `versions.tf` | Terraform >= 1.6, `hashicorp/aws ~> 5.40`. No backend block: this module is planned with fake credentials and owns no state. |
| `providers.tf` | The provider with `region`, the three `skip_*` arguments the task requires, and `default_tags`. |
| `variables.tf` | Inputs, with the two validations that matter (see below). |
| `main.tf` | Networking, security group, instance, and the `user_data` rendering. |
| `outputs.tf` | `instance_public_ip`, `app_port`, plus `app_url` and `ssh_command`. |
| `templates/user_data.sh.tpl` | The whole bootstrap: user, Docker, build, systemd, firewall, health check. |

### Networking

A VPC, one subnet, and the three pieces that make the subnet actually public: an internet
gateway, a `0.0.0.0/0` route, and the route table association. A CIDR block on its own is not
a public subnet; without the IGW and the route, the instance gets a public IP and is still
unreachable. `map_public_ip_on_launch = true` and `associate_public_ip_address = true` cover
the address itself.

No data sources anywhere: `plan` has to run offline against fake credentials, and a data
source would call AWS. The availability zone is derived as `"${var.aws_region}a"` for the same
reason.

### Security group

- `22/tcp` from `var.ssh_cidr` only. The variable is **required** and **validated**: it must
  parse as a CIDR and it must not be `0.0.0.0/0`. A default here would either be somebody
  else's IP or an open door.
- `app_port` from `0.0.0.0/0`. That is the one port this box exists to serve.
- Egress open, because the first-boot bootstrap has to `apt-get` and pull its base image.
- Nothing else. No port ranges, no `-1` inbound.

### user_data

Rendered by `templatefile()` and run once, as root, by cloud-init:

1. Creates the non-root `intern` user with a `NOPASSWD` sudoers file, and validates it with
   `visudo -cf` before moving on.
2. Installs Docker from Docker's own signed apt repository (not `docker.io`, not a `curl | sh`
   installer), then `systemctl enable --now docker`.
3. Writes the real `Dockerfile` and `app/app.py` from part 1, byte for byte, and runs
   `docker build`. Terraform embeds both with `filebase64()` from `../intern-task-app/`, so
   there is exactly one copy of that source in the repo and the box cannot drift from it.
4. Installs a systemd unit, `intern-task-app.service`, that runs the container with
   `--publish 5000:5000 --read-only --tmpfs /tmp`, `Restart=always`, and `enable`s it. It comes
   back after a reboot without anyone logging in.
5. Configures the host firewall: `ufw` default deny inbound, allow the app port from anywhere,
   allow SSH only from `var.ssh_cidr`. This is the second layer behind the security group, and
   it is neither "disabled" nor "allow everything".
6. Polls `http://127.0.0.1:5000/healthz` for up to 60s and logs whether the container actually
   came up. cloud-init has no idea whether the service works, so the script checks instead of
   assuming.

One caveat I am keeping rather than hiding: Docker publishes ports through its own DNAT and
FORWARD rules, which `ufw`'s INPUT chain never sees. That is why the container is published on
exactly one port, the one port this host is supposed to expose. There is no other published
container port for those rules to let through.

### The `user_data` replacement problem

Changing `user_data` normally forces a new instance, because AWS cannot push new user data into
a running box: cloud-init only runs at first boot. Replacing the instance for that reason is a
destructive no-op for the service that is already running.

Fix: `user_data_replace_on_change = false` on `aws_instance`. The other legitimate option,
`lifecycle { ignore_changes = [user_data] }`, hides the change from the plan entirely. This
keeps it visible: you see that the running box is on older bootstrap code than the repo, and
you can decide to replace it deliberately.

Measured, not assumed (see the verification section): with the flag at its default, a changed
`user_data` produces `must be replaced`; with the flag set to `false`, the same change produces
`will be updated in-place` and `0 to destroy`.

```bash
cd intern-task-terraform/terraform
export AWS_ACCESS_KEY_ID=fake AWS_SECRET_ACCESS_KEY=fake AWS_DEFAULT_REGION=us-east-1
terraform fmt -check -recursive
terraform init -backend=false
terraform validate
echo 'ssh_cidr = "203.0.113.10/32"' > terraform.tfvars   # your own IP
terraform plan
```

---

## Part 3: the CI pipeline

`.github/workflows/intern-task-terraform-ci.yml` was broken independently of any Terraform in
the repo. What was wrong, and what each thing actually caused:

1. **No `working-directory`.** Every step ran at the repo root, where there is no Terraform
   configuration at all, so `terraform validate` failed with "No configuration files" before it
   ever looked at the module.
2. **`terraform validate` without `terraform init`.** Even from the right directory, validate
   needs the provider schema installed first, and init had no step at all.
3. **`init` was missing the flags a CI check needs.** `-backend=false` keeps CI off any remote
   state and out of a locking table; `-input=false` keeps it from ever waiting on a prompt.
4. **`plan` was never run.** The workflow only ran `fmt` and `validate`, so the fake-credential
   plumbing the task requires was never exercised. A module can pass `validate` and still fail
   to resolve.
5. **The path filters did not include the workflow file itself.** A pull request that only
   changed this workflow never triggered it, so the pipeline that validates the pipeline stayed
   untested.
6. **No `permissions` and no `concurrency`.** The job defaulted to the repository's token
   permissions instead of read-only, and two pushes in a row could run over each other.

What the workflow does now: `fmt -check -recursive -diff`, `init -backend=false -input=false`,
`validate`, `plan` with fake credentials, then `show` of the saved plan for the log. It runs in
`intern-task-terraform/terraform`, triggers on changes to the module *and* to the workflow, and
holds `permissions: contents: read`.

The app workflow (`intern-task-app-ci.yml`) needed no change: `docker build` plus
`kubeconform -strict` are the right floor checks, and the only thing that was missing was the
Dockerfile it builds.

---

## What I actually ran

Everything below was run against this tree. The environment I assembled it in has no Docker
daemon, no Kubernetes and no AWS account, so the checks that need those are listed separately
below as not run.

| Check | Result |
| --- | --- |
| `terraform fmt -check -recursive` | clean, no diff |
| `terraform init -backend=false` | aws provider 5.100.0 installed, lock file written |
| `terraform validate` | `Success! The configuration is valid.` |
| `terraform plan` with `AWS_*_KEY=fake`, `us-east-1` | `Plan: 11 to add, 0 to change, 0 to destroy.` with no AWS call |
| plan against a prior state with a changed `user_data`, flag `false` | `aws_instance.app will be updated in-place`, `0 to add, 5 to change, 0 to destroy`, no `forces replacement` on `user_data` |
| same plan with the flag set to `true` (control) | `aws_instance.app must be replaced`, `user_data ... # forces replacement`, `1 to destroy` |
| `kubeconform -summary -strict k8s/` | 2 resources, 2 valid, 0 invalid |
| rendered `user_data` (via `terraform console`) through `shellcheck -S style` | clean |
| rendered `user_data` through `bash -n` | syntax OK |
| base64 blocks decoded back out of the rendered `user_data` | identical to `intern-task-app/Dockerfile` and `intern-task-app/app/app.py` |
| `python3 app/app.py` + `curl /healthz`, `curl /` | `200 ok`, `200 hello from intern-task` |
| GitHub Actions on this pull request, `intern-task-app ci` | passed: `docker build` of the Dockerfile on a real runner, plus `kubeconform -strict` |
| GitHub Actions on this pull request, `intern-task-terraform ci` | passed: `fmt`, `init`, `validate` and `plan` with fake credentials, on a real runner |

The prior state used for the two `plan` rows was written by hand: there is no AWS account here,
so there was no real apply to produce one. The diff behaviour it exercises is the provider's
own.

The two CI rows are the runs on this pull request, so the image build and the whole Terraform
check chain also ran somewhere that has a Docker daemon, which this environment does not. The
workflow passes the required `ssh_cidr` explicitly for the plan, using the RFC 5737
documentation range.

**Not run here, and why:**

- `docker build` and `docker run`. No Docker daemon in this environment. This is the one thing
  I would check first on a machine that has Docker.
- `kind create cluster`, `kind load`, `kubectl apply`, `rollout status`, `port-forward`. Same
  reason: no Docker, no kind, no kubectl. The manifests are schema-valid and the port contract
  is consistent, but a real rollout is unverified.
- `terraform apply` and a real reboot test of the systemd unit. No AWS account, no credentials.

The commands for all three are in the sections above; the app and Terraform parts are written
to be run exactly as they are there.

## Notes

- No secrets anywhere: no keys, no credentials, no account ids. `terraform.tfvars` is
  gitignored, and only `terraform.tfvars.example` is committed.
- `.terraform.lock.hcl` is committed so CI resolves the same provider version as a local run.
