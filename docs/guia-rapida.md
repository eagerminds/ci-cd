# Guía rápida para los proyectos

Objetivo: integrar un proyecto con las operaciones corporativas sin escribir scripts propios ni
instalar nada en la máquina: solo Docker en local y GitHub Actions en CI.

## 1. Requisitos del proyecto

| Tecnología | Requisito |
|---|---|
| Maven | `pom.xml` con `<version>` (convención `X.Y.Z-SNAPSHOT`). Wrapper `mvnw` opcional. |
| Gradle | `./gradlew` y `version=X.Y.Z-SNAPSHOT` en `gradle.properties`. Librerías: plugin `maven-publish`. |
| Node / Angular / React | `package.json` con `version` y lockfile (`package-lock.json`, `yarn.lock` o `pnpm-lock.yaml`). Scripts `build` y `test` (o `test:ci`, sin modo watch). |
| PHP | `composer.json` + `composer.lock`. Script `test` de Composer o PHPUnit en `vendor/bin`. Versión por tags git (o `version` en composer.json). |
| .NET | `.sln` en la raíz (o `CICD_DOTNET_PROJECT`) y `<Version>` en `Directory.Build.props`. Proyectos de test con `coverlet.collector`. |
| Web estática | Carpeta `public/` (o `CICD_PACKAGE_SOURCE`) con `index.html`. Fichero `VERSION` opcional. |

Con los workflows reutilizables (o `image: auto`), un **`.tool-versions`** en el directorio del
proyecto dice la versión de su toolchain y con ella la imagen: `java 25`, `nodejs 26`, `php 8.5`,
`python 3.13`, `dotnet 10.0`, `swift 6.4`. Es el formato de asdf y mise, así que también fija la
versión en las máquinas de desarrollo. Sin él, la imagen `base` (proyectos Make o genéricos).

Además, según lo que se use:

- **Imagen Docker**: `Dockerfile` en la raíz. Lo habitual es copiar el artefacto ya construido:
  `COPY .cicd/artifacts/*.jar /app/app.jar` (Java), `COPY .cicd/artifacts/publish/ /app/` (.NET).
  El toolkit pasa siempre el build-arg `APP_VERSION`.
- **EKS**: `deploy/values.yaml` (y opcionalmente `deploy/values-<entorno>.yaml`) con los valores del
  [chart corporativo](../charts/app/values.yaml): puerto, probes, recursos, ingress, variables…
- **EC2 (CodeDeploy)**: `appspec.yml` en el bundle.
- **GitHub Packages (npm)**: el paquete se llama `@<owner>/<nombre>` (p. ej. `@eagerminds/ui-kit`).

## 2. Pide a plataforma (una vez por proyecto)

- Roles IAM de build y de deploy por entorno con trust OIDC para el repositorio ([seguridad.md](seguridad.md)).
- Recursos destino: repositorio ECR, servicio ECS / namespace EKS, bucket S3 + CloudFront, aplicación CodeDeploy…
- Proyecto en SonarQube/SonarCloud (o permiso de autoprovisión).
- Si el proyecto hace releases: la GitHub App de releases instalada en el repositorio.

## 3. Configura el repositorio en GitHub

*Settings → Secrets and variables → Actions* (variables y secretos) y *Settings → Environments*
(un entorno por destino de despliegue, con sus propias variables):

| Dónde | Variable | Ejemplo |
|---|---|---|
| Repositorio | `CICD_BUILD_ROLE_ARN` | `arn:aws:iam::123456789012:role/gh-demo-build` |
| Entorno `staging` | `CICD_AWS_ROLE_ARN` | `arn:aws:iam::123456789012:role/gh-demo-deploy-staging` |
| Entorno `staging` | `CICD_EKS_CLUSTER` | `eagerminds-staging` |
| Entorno `production` | `CICD_AWS_ROLE_ARN`, `CICD_EKS_CLUSTER` | … |

En el entorno `production`, activa *Required reviewers*: es la aprobación manual de los despliegues.
Las variables de organización (`CICD_AWS_REGION`, `SONAR_HOST_URL`, el secreto `SONAR_TOKEN`,
`CICD_CODEARTIFACT_DOMAIN`, los destinos de publicación `CICD_PUBLISH_<ECOSISTEMA>`) las mantiene
plataforma; un repositorio cambia su destino definiendo la suya (p. ej. `CICD_PUBLISH_NPM=npmjs`). Referencia completa: [configuracion.md](configuracion.md).

## 4. Escribe tu workflow

### Con un workflow reutilizable (lo habitual)

Un proyecto:

```yaml
name: ci-cd
on:
  pull_request:
  push:
    branches: [main]
    tags: ['v*']

permissions:
  contents: read
  packages: write    # GitHub Packages
  id-token: write    # AWS (CodeArtifact, despliegues) y npm --provenance

jobs:
  pipeline:
    uses: eagerminds/ci-cd/.github/workflows/project.yml@v1
    with:
      deploy: s3                   # opcional: el destino de cicd deploy
      environment: staging
    secrets: inherit
```

Varios proyectos generados por el repositorio, o un monorepo: [`projects.yml`](../examples/projects.yml).
Las entradas de cada workflow están en [configuracion.md](configuracion.md#workflows-reutilizables).

### Componiendo tus jobs con la action

Parte del ejemplo más cercano en [`examples/`](../examples) y ajusta:

1. **Imagen** (`image` de la action): `java:<8|11|17|21|25>`, `node:<18|20|22|24|26>` (y
   `-browsers` para 22, 24 y 26), `php:<8.1…8.5>`, `python:<3.11…3.15>`, `dotnet:<6.0|8.0|9.0|10.0>`,
   `swift:<6.0…6.4>` (paquetes SwiftPM); proyectos Make o genéricos, `base`; Swift/Xcode,
   `native` en un runner macOS ([ejemplo](../examples/swift-macos-app.yml)); para publicar imágenes o desplegar, `base`
   (el valor por defecto). La versión de la action fija la del toolkit: `@v1` usa las imágenes
   `<toolchain>-1`.
2. **Operaciones** (`run`): compón las que necesites, en el orden que quieras.
3. **Condiciones**: eventos (`pull_request`, `push` a ramas o tags, `workflow_dispatch`), `if:` y
   `needs:` son de GitHub y las decides tú.
4. **Estado entre jobs**: cada job empieza limpio. Sube `.cicd/` con `actions/upload-artifact`
   (`include-hidden-files: true`) y bájalo en los jobs que lo usen.
5. **Despliegues**: cada despliegue en un job con `environment: <entorno>` y el mismo nombre en la
   entrada `environment` de la action.
6. **Permisos**: `id-token: write` en los jobs que usan AWS (OIDC); `packages: write` en los que
   publican en GitHub Packages o GHCR; `contents: write` en los que publican una GitHub Release. Las
   imágenes runner son públicas: no hace falta `packages: read`.

Esqueleto mínimo:

```yaml
name: ci-cd
on:
  pull_request:
  push:
    branches: [main]

permissions:
  contents: read

jobs:
  build:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - uses: eagerminds/ci-cd/actions/cicd@v1
        with: { image: 'node:26', run: test }
      - uses: eagerminds/ci-cd/actions/cicd@v1
        with: { image: 'node:26', run: package }
      - uses: actions/upload-artifact@v4
        with: { name: cicd, path: .cicd/, include-hidden-files: true }

  deploy-staging:
    needs: build
    if: github.ref == 'refs/heads/main'
    runs-on: ubuntu-latest
    environment: staging
    permissions: { contents: read, id-token: write }
    steps:
      - uses: actions/checkout@v4
      - uses: actions/download-artifact@v4
        with: { name: cicd, path: .cicd }
      - uses: eagerminds/ci-cd/actions/cicd@v1
        env:
          CICD_S3_BUCKET: ${{ vars.CICD_S3_BUCKET }}
        with:
          run: deploy s3
          environment: staging
          aws-role-arn: ${{ vars.CICD_AWS_ROLE_ARN }}
          aws-region: ${{ vars.CICD_AWS_REGION }}
```

## 5. Prueba antes de mergear

- En local, con la misma imagen que usa CI:

  ```bash
  docker run --rm -v "$PWD:/workspace" ghcr.io/eagerminds/cicd-node:26-1 cicd info
  docker run --rm -v "$PWD:/workspace" ghcr.io/eagerminds/cicd-node:26-1 cicd test
  ```

  `cicd info` muestra tecnología detectada, versiones y configuración. Para `package docker`,
  añade `-v /var/run/docker.sock:/var/run/docker.sock`.
- `--dry-run` en cualquier operación muestra los cambios externos sin aplicarlos:
  `cicd deploy eks --dry-run`.
- Lanza el workflow desde la rama (`workflow_dispatch`) para validar los jobs de despliegue en un
  entorno de pruebas.

## 6. Releases

Con el workflow reutilizable:

```yaml
name: release
on:
  workflow_dispatch:
    inputs:
      increment: { type: choice, options: [patch, minor, major], default: patch }
permissions: { contents: write }
jobs:
  release:
    uses: eagerminds/ci-cd/.github/workflows/release.yml@v1
    with:
      increment: ${{ inputs.increment }}
    secrets: inherit       # RELEASE_APP_ID y RELEASE_APP_PRIVATE_KEY
```

1. Lanza el workflow de release (`workflow_dispatch`) sobre `main`.
2. `cicd release` fija la versión final, crea el tag `vX.Y.Z` y sube la siguiente versión de desarrollo.
3. El tag dispara tu workflow (`on: push: tags: ['v*']`), que construye y publica el artefacto final
   y despliega (producción con la aprobación del entorno).

Un tag empujado con el `GITHUB_TOKEN` no dispara workflows: empuja con el token de la GitHub App
(`CICD_GIT_TOKEN`, como en los [ejemplos](../examples)). Más detalle en [versionado.md](versionado.md).
