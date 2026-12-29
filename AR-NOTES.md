# ملاحظات بالعربي (لإياد)

الريبو ده فيه التحدي كامل من Atomity محلول. التحدي جزئين فوق بعض:

1. `intern-task-app/`: تطبيق صغير بـ Python، عايز Dockerfile ينزّله في image، وKubernetes
   يشغّله.
2. `intern-task-terraform/`: مطلوب Terraform يعمل EC2 instance ويجهّزه من الأول لآخره من
   خلال `user_data` (من غير ما تدخل تعمل حاجة بإيدك)، والـ instance ده هو اللي يشغّل نفس
   التطبيق بتاع الجزء الأول.

مهم: `main` فيه التحدي زي ما إتسلّم (الفولدرين والـ READMEs بتاعتهم والـ workflows). الحل
كله على branch اسمه `feat/atomity-challenge` ومفتوح منه PR رقم 1، وده اللي بيبان كأنه
التسليم الحقيقي (diff + وصف).

---

## الجزء الأول: التطبيق

**الـ port:** التطبيق بيقرا `PORT` ولو ملقاهوش بيقعد على 5000. أنا ثبّت 5000 بنفسي في كل
حاجة، مش سايبها على الـ default:

- الـ Dockerfile: `ENV PORT=5000` و`EXPOSE 5000`.
- الـ Deployment: `containerPort: 5000` والـ probes كلها على 5000.
- الـ Service: بيعرّض 80 وبيوصّلها على 5000.
- Terraform: نفس الرقم في الـ security group وفي `docker run -p` وفي الـ outputs.

الفكرة إن رقم واحد بس هو الحقيقة، وأي حاجة تانية بتشاور عليه.

**ليه الـ Dockerfile كده:**

- `python:3.12-slim` على مرحلتين. التطبيق مش محتاج أي مكتبة برة الـ standard library، فمفيش
  حاجة تتعمل install. بس المرحلة الأولى بتعمل `compileall` فلو فيه غلطة syntax الصورة
  بتفشل وقت الـ build، مش تقعد تعمل crash loop في الكلاستر.
- فيه user مش root برقم ثابت `10001`، والـ pod بيقفل على نفس الرقم.
- الصورة مفيش فيها curl، فالـ healthcheck بستخدم `urllib` من Python نفسه وبيضرب نفس
  `/healthz` اللي الـ probes بتضربه.

**ليه الـ Kubernetes كده:**

- `imagePullPolicy: IfNotPresent` لأن الصورة موجودة على الـ node بس بعد `docker build` و
  `kind load`. لو خليتها `Always` هيحاول يجيبها من registry مش موجود، ولو `Never` هتطلعلك
  `ErrImageNeverPull` من غير أي تفسير.
- readiness + liveness على `/healthz`. الـ readiness بتمنع الترافيك لحد ما التطبيق يرد،
  والـ liveness بتعمل restart لو التطبيق علّق، وبتبدأ متأخر شوية (10 ثواني) عشان أول boot.
- resources requests/limits، و`readOnlyRootFilesystem` وكل الـ capabilities مقفولة،
  و`runAsNonRoot`. التطبيق مش بيكتب أي حاجة على الديسك فأنا واخد الأمان ببلاش.
- الـ Service نوعه ClusterIP، لأن التحقق بتاع التحدي نفسه بيستخدم `kubectl port-forward`.

أوامر التجربة (على جهاز فيه Docker):

```bash
cd intern-task-app
docker build -t intern-task-app:local .
kind create cluster --name intern-task
kind load docker-image intern-task-app:local --name intern-task
kubectl apply -f k8s/
kubectl rollout status deployment/intern-task-app --timeout=60s
kubectl port-forward svc/intern-task-app 8080:80 &
curl -sf localhost:8080/healthz
curl -sf localhost:8080/
```

---

## الجزء التاني: Terraform

**الشبكة:** VPC وsubnet، ومعاهم التلاتة اللي بيخلوا الـ subnet public فعلاً: internet
gateway، وroute `0.0.0.0/0` عليه، وربط الـ route table بالـ subnet. كتير بيقف عند الـ CIDR
بس، وبعدها الـ instance بياخد public IP وبرضه مش بيتوصل.

**الـ security group:** SSH (22) من `var.ssh_cidr` بس، وهو variable مطلوب ومفيهوش default
(لأن مفيش default منطقي لـ "الـ IP بتاعي")، وفيه validation بيرفض `0.0.0.0/0`. والبورت
بتاع التطبيق بس هو اللي مفتوح للعالم. الـ egress مفتوح لأن أول boot محتاج يعمل `apt-get` و
يسحب الـ image.

**الـ user_data بيعمل إيه بالترتيب:**

1. يعمل user اسمه `intern` (مش root) وعنده sudo من غير باسورد، وبيتأكد من ملف sudoers
   بـ `visudo -cf` قبل ما يكمل.
2. ينزّل Docker من الـ repo الرسمي بتاع Docker (مش `docker.io` ومش `curl | sh`).
3. يكتب الـ `Dockerfile` و`app.py` الحقيقيين بتاع الجزء الأول (Terraform بيبعتهم
   `filebase64()` من فولدر `intern-task-app`، يعني مفيش نسخة تانية ممكن تختلف)، ويعمل
   `docker build`.
4. يعمل systemd service اسمها `intern-task-app.service` بتشغّل الـ container و`enable`
   ليها، فبترجع لوحدها بعد أي reboot.
5. يشغّل firewall على الجهاز: كل حاجة مقفولة، البورت بتاع التطبيق مفتوح، والـ SSH من
   الـ CIDR بتاعك بس.
6. يستنى لحد ما `/healthz` يرد فعلاً، ويكتب في اللوج إذا التطبيق قام ولا لأ.

**مشكلة الـ user_data اللي بتعمل replace للـ instance:** AWS مش بيقدر يبعت user_data جديدة
لـ instance شغالة، لأن cloud-init بيشتغل أول مرة بس. فالـ default إن أي تغيير في user_data
معناها instance جديد، وده بيدمّر حاجة شغالة من غير أي فايدة.

الحل اللي اخترته: `user_data_replace_on_change = false`. فيه حل تاني شرعي
(`lifecycle { ignore_changes = [user_data] }`)، بس ده بيخفي التغيير خالص من الـ plan. أنا
عايز التغيير يبان: تشوف إن الجهاز شغّال على نسخة قديمة من الـ bootstrap وتقرر إنت.

وده متقاس مش مفترض: جرّبت الـ plan مرتين، مرة والفلاج `false` ومرة `true`:

- `false`: `aws_instance.app will be updated in-place` و`0 to destroy`.
- `true`: `aws_instance.app must be replaced` و`user_data ... # forces replacement`.

الأوامر:

```bash
cd intern-task-terraform/terraform
export AWS_ACCESS_KEY_ID=fake AWS_SECRET_ACCESS_KEY=fake AWS_DEFAULT_REGION=us-east-1
terraform fmt -check -recursive
terraform init -backend=false
terraform validate
echo 'ssh_cidr = "203.0.113.10/32"' > terraform.tfvars   # حط الـ IP بتاعك
terraform plan
```

---

## الـ CI: إيه اللي كان بايظ وإيه اللي صلّحته

الـ workflow بتاع Terraform كان بايظ لوحده، مش عشان الـ Terraform اللي هتكبه:

1. مفيش `working-directory`، فكل الأوامر كانت بتشتغل من root الريبو اللي مفيهوش أي Terraform،
   و`validate` كانت بتفشل بـ "No configuration files".
2. `validate` من غير `init`، ومفيش خطوة init أصلاً، والـ validate محتاج الـ provider schema.
3. `init` ناقصها `-backend=false` و`-input=false`.
4. مفيش `plan` خالص، يعني الـ skip_* اللي التحدي بيطلبها عمرها ما اتجربت.
5. الـ `paths` مكانش فيها ملف الـ workflow نفسه، فأي PR بيعدّل الـ workflow مكانش بيشغّله.
6. مفيش `permissions` ولا `concurrency`.

دلوقتي الـ workflow بيعمل: `fmt -check -recursive`، `init -backend=false`، `validate`،
`plan` بكريدنشيالز وهمية، وبعدها `show` للـ plan في اللوج. وكمان بيشتغل لما الـ workflow
نفسه يتغير، ومعاه `permissions: contents: read`.

الـ workflow بتاع التطبيق مش محتاج تعديل: `docker build` + `kubeconform` هما أقل حاجة
مطلوبة، والناقص كان الـ Dockerfile نفسه.

---

## اللي اتجرب فعلاً واللي لأ (مهم)

اتجرب فعلاً في البيئة اللي كتبت فيها الحل:

- `terraform fmt -check` نضيف، `init` نزّل aws provider، `validate` نجح.
- `terraform plan` بكريدنشيالز وهمية وطلع `11 to add` من غير أي اتصال بـ AWS.
- تجربة الـ user_data (in-place مع `false` / replace مع `true`) زي ما فوق.
- `kubeconform -strict` على الـ manifests: 2 valid و0 invalid.
- الـ user_data اللي Terraform بيطلعها: `bash -n` تمام، و`shellcheck` نضيف.
- فكيت الـ base64 اللي جوه الـ user_data: طلع مطابق حرف بحرف للـ Dockerfile ولـ `app.py`.
- شغّلت `app.py` بـ Python عادي: `/healthz` رد `200 ok` و`/` رد `hello from intern-task`.

وكمان الـ CI على الـ PR نفسه نجح: الـ workflow بتاع التطبيق عمل `docker build` على runner
حقيقي فيه Docker (وده اللي مكنش موجود في البيئة اللي كتبت فيها الحل)، والـ workflow بتاع
Terraform عمل `fmt` و`init` و`validate` و`plan` بكريدنشيالز وهمية.

اللي **مش** اتجرب، والسبب:

- `docker build` و`docker run`: مفيش Docker في البيئة دي. ده أول حاجة تعملها على جهازك.
- `kind` و`kubectl apply` وrollout: مفيش Docker ولا kind ولا kubectl.
- `terraform apply` وتجربة الـ reboot: مفيش AWS account ولا credentials.

مفيش أي سر أو مفتاح أو account id في الريبو. الـ `terraform.tfvars` متجاهل في `.gitignore`،
والمرفوع `terraform.tfvars.example` بس.
