# k8s-ec2-deploy-lab

A small Python HTTP service, packaged once and deployed two ways: to a local
Kubernetes cluster, and to an AWS EC2 instance that Terraform provisions
entirely through `user_data`, with no provisioners and no configuration
management agent. CI validates both halves offline, so neither a cloud account
nor a running cluster is needed to check the work.

## Layout

```
app/app.py                      dependency-free Python service (stdlib only)
Dockerfile                      multi-stage build, non-root runtime
.dockerignore
k8s/deployment.yaml             Deployment with probes, limits, securityContext
k8s/service.yaml                Service on 80, forwarding to the app's port
terraform/versions.tf           Terraform and provider constraints
terraform/providers.tf          AWS provider, planning without credentials
terraform/main.tf               VPC, public subnet, security group, instance
terraform/variables.tf          Inputs, with validation
terraform/outputs.tf            Instance IP, port, URL, SSH command
terraform/templates/user_data.sh.tpl   First-boot bootstrap script
.github/workflows/              app job (build + schema), terraform job (fmt/init/validate/plan)
```

## The app

`app/app.py` serves `/healthz` (returns `200 ok`) and `/` (returns
`200 hello from deploy-lab`). It listens on the port in `PORT`, defaulting to
`5000`.

## Engineering decisions

**The image never comes from a registry.** It is built on the machine and
loaded into the cluster with `kind load docker-image`, so `imagePullPolicy:
IfNotPresent` uses the local copy. It is deliberately not `Never`: with
`Never`, a missing image leaves a pod that cannot start and no attempt to say
why, while `IfNotPresent` lets the kubelet try a pull and surface a real
`ImagePullBackOff` event when the image was not loaded.

**One port, agreed everywhere.** The Dockerfile pins `ENV PORT=5000` and
`EXPOSE 5000`; the Deployment uses a named container port `http` on 5000, both
probes target `http`, the Service forwards `port: 80` to `targetPort: http`,
and Terraform's `app_port` defaults to 5000 and is passed into the bootstrap.
Nothing repeats a bare number where it could drift.

**`user_data_replace_on_change = false`.** cloud-init runs once, at first boot,
and AWS cannot push new user data into a running instance. The provider's
default is to treat a changed `user_data` as a reason to destroy and recreate
the instance, which would take the service down for an edit it could not apply
anyway. Setting the argument to `false` updates the attribute in place and
leaves the instance running. The tradeoff is honest: the plan still shows the
change, so you can see that the box is running older bootstrap code than the
repo, but nothing applies it. To roll it out you replace the instance on
purpose, with `terraform apply -replace=aws_instance.app`.

**A subnet that is actually public.** A CIDR block alone does not make a
subnet reachable. It needs an internet gateway, a route table with `0.0.0.0/0`
pointing at that gateway, an association between the two, and
`map_public_ip_on_launch` so the instance gets an address at all. All four are
here, and the instance depends on the association, so the order is enforced
rather than assumed.

**Least privilege in the security group, repeated on the host.** SSH is open
only to `var.ssh_cidr`, which has no default on purpose, and which rejects
`0.0.0.0/0` at validation time. The only port open to the world is the app
port. Egress stays open because the first boot has to install packages and
pull a base image. The instance's own UFW rules mirror the same policy, so a
mistake in one layer is not enough to expose the box. One caveat is documented
rather than hidden: Docker publishes ports through its own forwarding rules,
which bypass UFW's input chain, which is why exactly one port is ever
published.

**No provisioners.** Everything the instance needs at boot is in `user_data`.
The Dockerfile and `app.py` are embedded as base64 at plan time, so the
instance builds the same image the cluster loads and there is one copy of the
source in the repo. The bootstrap installs Docker from Docker's own signed apt
repository, creates a non-root operator user with passwordless sudo, installs a
systemd unit so the container survives reboots, and then polls `/healthz` so
the script only reports success when the service actually answers.

**Planning without an AWS account.** The provider skips credential, account and
region validation, so `terraform plan` resolves a complete plan against
placeholder credentials without calling AWS. CI runs that plan, not just
`fmt` and `validate`, because those two never prove the module resolves.

**IMDSv2 required, root volume encrypted.** `http_tokens = "required"` closes
the IMDSv1 request path that instance-credential theft relies on, and the root
volume is gp3 with encryption on.

**Non-root container.** The runtime stage runs as uid/gid 10001 with a
read-only root filesystem, no privilege escalation, and all capabilities
dropped; the pod security context pins the same uid. `PYTHONDONTWRITEBYTECODE`
is set so the app never needs to write to its own filesystem.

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

Re-running `plan` must not show the instance as replaced. That is what
`user_data_replace_on_change = false` is for.

### The image on its own

```bash
docker build -t deploy-lab:local .
docker run --rm -p 8080:8080 -e PORT=8080 deploy-lab:local
curl localhost:8080/healthz
```

## What CI checks

The app job builds the image and runs `kubeconform -strict` over `k8s/`. The
terraform job runs `fmt -check -recursive`, `init -backend=false`, `validate`,
and a real `plan` against placeholder credentials inside `terraform/`. Neither
job deploys anything: a green run means the configuration builds, is
schema-valid and resolves, not that an instance boots.

## Note

This project was built as a training exercise, and the bundled application is a
small educational example service.
