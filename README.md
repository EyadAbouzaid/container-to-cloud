# container-to-cloud

A small Python HTTP service, containerized and deployed two ways: to a local
Kubernetes cluster, and to an AWS EC2 instance that Terraform provisions
entirely through `user_data`, with no provisioners. CI validates both halves
offline, so neither a cloud account nor a running cluster is needed to check
the work.

## Layout

```
app/app.py             dependency-free Python service (standard library only)
Dockerfile             python:3.12-slim, copies app/ and runs app.py
k8s/                   Deployment and Service for a local cluster
terraform/             VPC, public subnet, security group, EC2 instance
.github/workflows/     two CI jobs: app (build + schema), terraform (fmt/init/validate)
```

## The app

`app/app.py` serves `/healthz` (returns `200 ok`) and `/` (returns
`200 hello from deploy-lab`). It listens on the port in `PORT`, defaulting to
`5000`.

## Engineering decisions

**`imagePullPolicy: Never`.** The image only ever exists on the node, loaded
with `kind load docker-image`. There is no registry, so a pull would fail
slowly and confusingly. `Never` makes a missing image fail immediately, with
the real reason in the pod events.

**One port everywhere.** The container port, both probes, the Service
`targetPort`, and the EC2 bootstrap all use `5000`. The Service exposes port
`80` and forwards to `5000`, so anything that drifts out of agreement shows up
as a Service that resolves but times out, which is the most common failure
here.

**`lifecycle { ignore_changes = [user_data] }`.** cloud-init runs once, at
first boot. AWS cannot push new `user_data` to an instance that is already
running, and the provider's default is to replace the instance whenever that
attribute changes. Ignoring the attribute stops an unrelated edit from
planning a destroy and recreate. The tradeoff is real and worth stating:
bootstrap changes then never reach the machine, silently. To apply one, replace
the instance on purpose with `terraform apply -replace=aws_instance.app`.

**A subnet that is actually public.** A CIDR block alone does not make a
subnet reachable. It needs an internet gateway, a route table with `0.0.0.0/0`
pointing at that gateway, an association between the two, and
`map_public_ip_on_launch` so the instance gets an address at all. All four are
here. Remove any one of them and the instance is unreachable from outside
while the plan still looks fine.

**Least-privilege security group, mirrored on the host.** SSH is limited to
`var.ssh_cidr`, which has no default on purpose: there is no sensible default
for "my IP". Only the app port is open to the world. The instance's own UFW
rules repeat that policy, so a mistake in one layer is not enough to expose
the box.

**No provisioners.** Everything the instance needs at boot is in `user_data`.
The Dockerfile and `app.py` are read at plan time and embedded as base64, so
the instance builds the same image the local cluster loads, and boot does not
depend on fetching anything from a repository.

**Planning without an AWS account.** The provider skips credential, account
and region validation, so `terraform plan` resolves a complete plan against
placeholder credentials without calling AWS. That is what makes the module
checkable in CI and on a laptop.

**IMDSv2 required.** `http_tokens = "required"` closes the IMDSv1 request
path, which is what most instance-credential theft still relies on.

## Running it

### Kubernetes, with kind

```bash
docker build -t deploy-lab:local .
kind create cluster --name deploy-lab
kind load docker-image deploy-lab:local --name deploy-lab
kubectl apply -f k8s/
kubectl rollout status deployment/deploy-lab --timeout=60s

kubectl port-forward svc/deploy-lab 8080:80 &
curl -sf localhost:8080/healthz   # ok
curl -sf localhost:8080/          # hello from deploy-lab
```

### Terraform, plan only

```bash
cd terraform
export AWS_ACCESS_KEY_ID=fake
export AWS_SECRET_ACCESS_KEY=fake
export AWS_DEFAULT_REGION=us-east-1

terraform init -backend=false
terraform validate
terraform plan -var 'ssh_cidr=203.0.113.10/32'
```

Re-running `plan` must not show the instance as replaced. That is what the
`ignore_changes` on `user_data` is for.

### The image on its own

```bash
docker build -t deploy-lab:local .
docker run --rm -p 8080:8080 -e PORT=8080 deploy-lab:local
curl localhost:8080/healthz
```

## What CI checks

The app job builds the image and runs `kubeconform -strict` over `k8s/`. The
terraform job runs `fmt -check -recursive`, `init -backend=false` and
`validate` inside `terraform/`. Neither job deploys anything: a green run means
the config builds and is schema-valid, not that an instance boots.

## Note

This project was built as a training exercise, and the bundled application is
a small educational example service.
