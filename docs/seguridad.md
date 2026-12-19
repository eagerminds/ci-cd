# Seguridad

## Principios aplicados por el toolkit

| Control | Implementación |
|---|---|
| Sin credenciales de larga duración | OIDC de GitHub Actions (`permissions: id-token: write` + `CICD_AWS_ROLE_ARN`); aviso en cada uso de claves estáticas |
| Mínimo privilegio | Un rol de build y uno de deploy por entorno; trust restringido a repositorio, rama o entorno; permisos del `GITHUB_TOKEN` por job |
| Secretos fuera de logs | Tokens de runtime (OIDC, CodeArtifact, ECR, STS, GitHub Packages, Sonar) enmascarados en logs, comandos e informes; nunca `set -x`; tokens pasados por variables de entorno o stdin, no escritos en ficheros del workspace; la action pasa las variables al contenedor por nombre, nunca su valor en la línea de comandos |
| Validación de entradas | Todos los parámetros se validan (enumerados, regex de nombres AWS/K8s, URIs S3, duraciones, ficheros, imagen de la action) antes de ejecutar nada |
| Despliegues controlados | Jobs con `environment:` (reglas de protección y revisores de GitHub); entornos protegidos solo aceptan releases; publicación bloqueada en PRs |
| Integridad de releases | Tags solo vía `cicd release`; la build de tag valida que el descriptor coincide; tag/versión existentes no se sobrescriben |
| Rollback seguro | EKS con rollback automático en fallo; ECS detecta el circuit breaker; CodeDeploy reporta el error |
| Trazabilidad | Cabecera con repositorio/commit/build/entorno; informe JSON por operación (con `run_id`); resumen del job; etiquetas OCI en imágenes; anotaciones en Kubernetes; descripción en Helm/CodeDeploy; metadatos en objetos S3; sesión STS `github-<repo>-<run>` en CloudTrail |
| Firma de apps macOS | Certificado *Developer ID* en un keychain temporal con contraseña aleatoria, solo durante `cicd package`; al salir se borran el keychain, la clave de API y los perfiles, y se restaura la lista de keychains; secretos en un entorno de GitHub limitado a `main` y tags ([ADR-0006](adr/0006-firma-macos.md)) |
| Cadena de suministro | Imágenes runner propias, construidas desde imágenes oficiales; kubectl, Helm, Docker buildx y Composer verificados por checksum; versiones fijadas en `images/versions.env` (también la AWS CLI); las imágenes se publican desde el workflow de este repositorio |

## Configurar OIDC (plataforma, una vez por cuenta AWS)

En AWS IAM: *Identity providers → Add provider → OpenID Connect*:

- **Provider URL**: `https://token.actions.githubusercontent.com`
- **Audience**: `sts.amazonaws.com`

## Roles por repositorio

El `sub` del token OIDC de GitHub identifica el repositorio y el contexto del job:

| Contexto del job | `sub` |
|---|---|
| Push a una rama | `repo:eagerminds/<repo>:ref:refs/heads/main` |
| Tag | `repo:eagerminds/<repo>:ref:refs/tags/v1.2.0` |
| Pull request | `repo:eagerminds/<repo>:pull_request` |
| Job con `environment:` | `repo:eagerminds/<repo>:environment:production` |

**Rol de build** (push a ECR, CodeArtifact) — pushes a `main` y tags del repositorio:

```json
{
  "Version": "2012-10-17",
  "Statement": [{
    "Effect": "Allow",
    "Principal": { "Federated": "arn:aws:iam::123456789012:oidc-provider/token.actions.githubusercontent.com" },
    "Action": "sts:AssumeRoleWithWebIdentity",
    "Condition": {
      "StringEquals": { "token.actions.githubusercontent.com:aud": "sts.amazonaws.com" },
      "StringLike": {
        "token.actions.githubusercontent.com:sub": [
          "repo:eagerminds/demo-app:ref:refs/heads/main",
          "repo:eagerminds/demo-app:ref:refs/tags/v*"
        ]
      }
    }
  }]
}
```

**Rol de deploy de producción** — solo jobs del entorno *production* de ese repositorio:

```json
"StringEquals": {
  "token.actions.githubusercontent.com:aud": "sts.amazonaws.com",
  "token.actions.githubusercontent.com:sub": "repo:eagerminds/demo-app:environment:production"
}
```

Define `CICD_BUILD_ROLE_ARN` como variable del repositorio y `CICD_AWS_ROLE_ARN` como variable de
cada entorno (rol de deploy del entorno), y pásalos a la action con `aws-role-arn`.

Las imágenes runner no necesitan ningún rol de AWS: son públicas en GHCR y se descargan sin
credenciales (ver [visibilidad](actualizacion.md#visibilidad-del-repositorio-y-de-las-imágenes)).

### Permisos mínimos orientativos

| Operación | Acciones IAM |
|---|---|
| `publish ecr` | `ecr:GetAuthorizationToken`, `ecr:BatchCheckLayerAvailability`, `ecr:InitiateLayerUpload`, `ecr:UploadLayerPart`, `ecr:CompleteLayerUpload`, `ecr:PutImage`, `ecr:BatchGetImage` (repo concreto) |
| CodeArtifact | `codeartifact:GetAuthorizationToken`, `codeartifact:GetRepositoryEndpoint`, `codeartifact:ReadFromRepository`, `codeartifact:PublishPackageVersion`, `codeartifact:PutPackageMetadata`, `sts:GetServiceBearerToken` |
| `deploy eks` | `eks:DescribeCluster` + acceso al clúster (EKS access entry / RBAC limitado al namespace) |
| `deploy ecs` | `ecs:DescribeServices`, `ecs:DescribeTaskDefinition`, `ecs:RegisterTaskDefinition`, `ecs:UpdateService`, `ecs:ListTaskDefinitions`, `ecs:TagResource`, `iam:PassRole` (roles de la task) |
| `deploy ec2` | `s3:PutObject` (bucket de bundles), `codedeploy:CreateDeployment`, `codedeploy:GetDeployment*`, `codedeploy:ListDeployments`, `codedeploy:BatchGetDeployments`, `codedeploy:GetApplicationRevision`, `codedeploy:RegisterApplicationRevision`. Con Docker, el **rol de las instancias** (no el del pipeline) necesita `ecr:GetAuthorizationToken`, `ecr:BatchGetImage` y `ecr:GetDownloadUrlForLayer` del repositorio |
| `deploy lambda` | `lambda:GetFunctionConfiguration`, `lambda:UpdateFunctionCode`, `lambda:PublishVersion`, `lambda:GetAlias`, `lambda:UpdateAlias`, `lambda:CreateAlias`, `lambda:ListVersionsByFunction` (función concreta); `s3:PutObject` si se sube por S3; funciones de imagen: la política del repositorio ECR debe permitir a Lambda descargarla |
| `deploy s3` | `s3:ListBucket`, `s3:PutObject`, `s3:DeleteObject`, `s3:GetObject` (bucket web y releases), `cloudfront:CreateInvalidation`, `cloudfront:GetInvalidation` |
| `publish s3 --composer-url` | `s3:ListBucket`, `s3:GetObject`, `s3:PutObject` (prefijo del repositorio Composer) |

**Buckets de sitios** (documentación, webs estáticas): privados, con *Block Public Access* y servidos
por CloudFront con *Origin Access Control*, nunca como *website endpoint* público. Para que solo la
organización vea la documentación de una API interna, protege la distribución (CloudFront con
autenticación en el borde, una VPN o una red interna) o despliega la imagen Docker del sitio dentro
del clúster.

## Permisos del `GITHUB_TOKEN`

Declara `contents: read` en el workflow y amplía solo en el job que lo necesite (si un job define
su propio bloque `permissions`, este sustituye al del workflow). Las imágenes runner son públicas:
la action no necesita `packages: read`.

| Job | Permisos |
|---|---|
| Build, test, Sonar | `contents: read` |
| AWS (publish ecr/codeartifact/s3, deploy, rollback) | `contents: read`, `id-token: write` |
| GitHub Packages, GHCR | `contents: read`, `packages: write` |
| GitHub Releases (`publish github` de Swift, Python, PHP, make, generic) | `contents: write`, solo en el job que publica en los tags |
| `pr comment` | `contents: read`, `pull-requests: write` |
| `pr approvals` | `contents: read`, `pull-requests: read` (los equipos se leen con `CICD_APPROVALS_TOKEN`, `read:org`) |
| `deploy github-pages` | `contents: write`, solo en el job del despliegue (con un environment protegido) |
| npmjs con `--provenance` | `contents: read`, `id-token: write` (y el secreto `NPM_TOKEN`) |
| Release | ninguno: el checkout y el push usan el token de la GitHub App (`CICD_GIT_TOKEN`) |

## GitHub

- **Environments**: usa entornos `test`/`staging`/`production`; en producción, *Required reviewers*
  y *Deployment branches and tags* limitados a tags `v*`.
- **Rulesets / branch protection**: PR obligatoria a `main`; la GitHub App de releases en la lista
  de *bypass* para empujar el commit y el tag de la release.
- **Secretos** para `SONAR_TOKEN`, `NPM_TOKEN` y cualquier valor sensible; nunca en `vars`.
- **Pull requests de forks**: no reciben secretos ni token OIDC, y su `GITHUB_TOKEN` es de solo
  lectura. Nunca publiques, firmes ni despliegues desde `pull_request_target`.
- **Repositorios públicos**, empezando por el propio cicd (la visibilidad de cada proyecto es
  independiente, [ADR-0007](adr/0007-visibilidad.md)):
  - **Settings → Actions → General → Approval for running fork pull request workflows**: exige
    aprobación al menos para los colaboradores externos nuevos, para que una PR no ejecute nada
    sin que alguien la haya revisado.
  - Los logs y los artefactos de los workflows son públicos. Los secretos salen enmascarados, pero
    no imprimas datos internos ni subas como artefacto nada que no pueda ser público.
  - Secretos solo en *Environments* con *Deployment branches and tags* limitados (`main`, `v*`),
    nunca en el código, en `vars` ni en las imágenes.
- **El propio cicd**: todos los proyectos ejecutan lo que apunta `v1`, así que quien puede empujar a
  `main` o mover los tags `v*` ejecuta código en todos ellos. Limita la escritura del repositorio a
  sus mantenedores y protege `main` y los tags `v*` con rulesets, comprobando que los workflows
  `release` e `images` siguen pudiendo crear sus commits y tags. Tiene activados *secret
  scanning* con *push protection*, las alertas de Dependabot y *private vulnerability reporting*
  ([SECURITY.md](../SECURITY.md)), y la GitHub App de las releases es privada (solo se instala en
  `eagerminds`).
- **GitHub Pages**: los sitios son **públicos para cualquiera**, también los de repositorios
  privados, salvo con GitHub Enterprise Cloud (Pages con control de acceso). No despliegues en
  Pages la documentación de una API interna: usa S3 + CloudFront protegido o la imagen Docker.
- **Aprobaciones de pull request** (`pr approvals`): `CICD_APPROVALS_TOKEN` solo necesita leer
  los miembros de los equipos (`read:org`); mejor un token de una GitHub App que uno personal.
  Exige además la aprobación en las reglas de la rama, para que no dependa solo del pipeline.
- **Firma de Apple**: certificado, clave de API de App Store Connect (rol *Developer*) y perfiles
  como secretos del entorno `apple-signing`, con *Deployment branches and tags* limitado a `main` y
  `v*`; revoca la clave y rota el certificado si alguien con acceso deja el equipo.
- **Runners**: los de GitHub por defecto. Los autohospedados, solo en repositorios privados (en
  uno público, una PR de un fork podría ejecutar código en la máquina). Que sean efímeros, porque
  la action ejecuta un contenedor con el socket de Docker de la máquina, y con `image: native` en
  un Mac, con un usuario dedicado al runner.
