# ShortLink Service#

A URL shortener built with **Spring Boot 3 and Java 21**, shipped through a fully automated **CI/CD pipeline to Microsoft Azure**. A push to `main` is built, tested, security-scanned, published to a private registry, deployed to a VM and health-checked, with no manual steps and an automatic rollback if the new version is unhealthy.

The application is deliberately small. The point of the project is the delivery pipeline around it.

![CI/CD architecture](docs/CI_CD_Architecture.png)

---

## Highlights

- **Two-stage pipeline.** CI (`ci.yml`) validates every push and pull request. CD (`deploy.yml`) starts only after CI succeeds on `main`.
- **Shift-left security.** Trivy scans the container image and fails the build on fixable CRITICAL or HIGH vulnerabilities.
- **Keyless Azure access.** GitHub authenticates to Azure with OIDC federation. No passwords or service-principal secrets are stored, and only the `main` branch is allowed to deploy.
- **Immutable releases.** Each image is tagged with the commit SHA, so every deployment maps to exactly one commit.
- **No open SSH.** The pipeline triggers the deployment through `az vm run-command`, so port 22 stays closed.
- **Least-privilege VM.** The VM pulls images using a managed identity that holds only the `AcrPull` role.
- **Self-healing deploys.** The deploy script polls `/actuator/health`. If the new container is unhealthy, it rolls back to the last known good image.
- **Low cost.** Runs on Azure free-tier resources (Standard Container Registry and a B2ats v2 VM) and is torn down after use.

## Architecture

```
Developer ──push──▶ GitHub ──▶ GitHub Actions
                                  │
        CI:  test → compose validate → build → Trivy scan
                                  │ (scan passed)
        CD:  OIDC login → build image → push to ACR (tag = commit SHA)
                                  │
                   az vm run-command  ──▶  Azure Linux VM
                                              │ managed identity
                                              ├─ pull image from ACR
                                              ├─ docker compose up -d
                                              └─ health check → success │ rollback
```

| Layer | Technology |
|---|---|
| Application | Spring Boot 3.3, Java 21, Spring Web, Spring Data JPA, Bean Validation |
| Persistence | H2 (runtime) |
| Observability | Spring Boot Actuator (`/actuator/health`) |
| Containers | Multi-stage Dockerfile, non-root runtime user, Docker Compose |
| CI | GitHub Actions, Maven, Trivy (SonarCloud planned) |
| Registry | Azure Container Registry |
| Hosting | Azure Linux VM, Docker Engine |
| Identity | GitHub OIDC federation (CI to Azure), managed identity (VM to ACR) |

## Pipeline in detail

### CI (`.github/workflows/ci.yml`)
1. Check out the code and set up JDK 21 with Maven caching.
2. Compile and run tests (`mvn test-compile test`).
3. Validate the Compose file and build the image.
4. Scan the image with Trivy and fail on fixable CRITICAL or HIGH findings.

### CD (`.github/workflows/deploy.yml`)
1. Triggered by `workflow_run` once CI has completed successfully on `main`.
2. Log in to Azure with OIDC and log in to ACR.
3. Build the image with Buildx and push it as `<registry>/shortlink-service:<commit-sha>`.
4. Run `deploy/remote-deploy.sh` on the VM via `az vm run-command`.
5. The script pulls the image, restarts the stack, waits for a healthy `/actuator/health`, and records the new tag as the last known good version. On failure it redeploys the previous tag.

### Security model
| Concern | Approach |
|---|---|
| Cloud credentials in CI | None stored; short-lived OIDC tokens |
| Who may deploy | Federated credential scoped to `repo:<owner>/<repo>:ref:refs/heads/main` |
| What the VM may do | Pull from the registry only (`AcrPull`) |
| Network exposure | SSH closed; only the application port is open |
| Image supply chain | Base images pinned by digest; Trivy gate in CI |

## Run locally

Requirements: Docker with Compose.

```bash
git clone https://github.com/Yash-Puranik/url-shortener.git
cd url-shortener
docker compose up --build
```

Check that it is running:

```bash
curl http://localhost:8080/actuator/health
```

Run the tests without Docker:

```bash
mvn test
```

## Repository layout

```
.
├── .github/workflows/
│   ├── ci.yml              # build, test, scan
│   └── deploy.yml          # push to ACR and deploy to the VM
├── deploy/
│   └── remote-deploy.sh    # runs on the VM: pull, restart, health check, rollback
├── src/                    # Spring Boot application
├── Dockerfile              # multi-stage build, non-root runtime
├── docker-compose.yml      # app + Redis stack
└── pom.xml
```

## Azure setup (one-time)

Provisioned once and then driven entirely by the pipeline:

- Resource group, Standard Container Registry and a Linux VM with Docker
- A system-assigned managed identity on the VM with the `AcrPull` role on the registry
- A GitHub OIDC app registration with a federated credential for `main`, holding `AcrPush` on the registry and permission to run commands on the VM
- Repository secrets: `AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID`

## Roadmap

- Integrate Redis as a caching layer for redirects (the container is provisioned and health-gated in Compose; the application integration is planned)
- Enable the SonarCloud quality gate in CI
- Scan and push the exact same image in CD, so the scanned artifact is the deployed artifact
- Infrastructure as Code (Bicep or Terraform) for the Azure resources

## Note on hosting

This project was deployed to Azure to demonstrate the pipeline end to end. The cloud resources are deleted after demonstration to avoid cost, so there is no permanent public URL.

