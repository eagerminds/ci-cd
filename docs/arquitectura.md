# Arquitectura

## Objetivos y reglas

| Regla | Cómo se cumple |
|---|---|
| Repositorio genérico y reutilizable | Este repositorio solo contiene operaciones comunes a todos los proyectos. Los workflows, jobs o pasos propios de un proyecto viven en ese proyecto. |
| Sin código CI/CD ad hoc en los proyectos | Los proyectos solo contienen sus workflows de GitHub Actions: una llamada a un workflow reutilizable de cicd o, si componen sus jobs, llamadas a la action `cicd`. Toda la lógica vive aquí. |
| Sin dependencias de la máquina | El toolkit solo se ejecuta dentro de sus imágenes Docker: ni los runners ni los desarrolladores necesitan bash, jq, toolchains ni un sistema operativo concreto, solo Docker. |
| Sin lógica de aplicación en las operaciones | Las particularidades se pasan como parámetros (flags o variables de GitHub). Los descriptores propios de la app (`Dockerfile`, `deploy/values*.yaml`, `appspec.yml`, `sonar-project.properties`) son configuración de la aplicación, no código CI/CD. |
| Sin duplicidades por lenguaje/versión | Un núcleo común; cada tecnología es un adaptador de un fichero; cada versión de toolchain es una línea en [`images/matrix.txt`](../images/matrix.txt). |
| Operaciones independientes y componibles | Cada operación es un comando autónomo. Los workflows reutilizables (`project.yml`, `projects.yml`, `release.yml`) son una capa opcional sobre la action: quien lo necesite compone sus propios jobs ([ADR-0008](adr/0008-workflows-reutilizables.md)). |
| Configuración, no código | La imagen sale del `.tool-versions` del proyecto (`image: auto`) y el destino de publicación de las variables `CICD_PUBLISH_<ECOSISTEMA>` de la organización o del repositorio. |
| Operaciones versionadas | La versión de la action fija la del toolkit y la de sus imágenes (`@v1` → `cicd-java:25-1`). Un cambio solo llega a un proyecto según la referencia que fije. |
| Independiente del proveedor | Todo lo específico de GitHub Actions está en un adaptador de proveedor y en la action ([ADR-0004](adr/0004-github-primero.md)). |

## Componentes

```
          ┌──────────────────── repositorio del proyecto ────────────────────┐
          │ .github/workflows/*.yml  (cuándo; unas diez líneas)              │
          │   uses: eagerminds/ci-cd/.github/workflows/project.yml@v1        │
          └───────────────┬──────────────────────────────────────────────────┘
          ┌───────────────┴──── workflows reutilizables de cicd ─────────────┐
          │ project.yml · projects.yml · release.yml  (qué y en qué orden)   │
          │   uses: eagerminds/ci-cd/actions/cicd@v1                         │
          │   with: { image: auto, toolkit-ref: <su versión>, run: test }    │
          └───────────────┬──────────────────────────────────────────────────┘
                          │ docker run (workspace, RUNNER_TEMP, socket, cachés, env)
┌──────────── imagen runner ghcr.io/eagerminds/cicd-<tech>:<toolchain>-<versión> ────────────┐
│ toolchain (JDK+Maven / Node / PHP+Composer / .NET SDK) + AWS CLI, kubectl, Helm, Docker CLI │
│ /opt/cicd ── toolkit cicd                                                                   │
│   bin/cicd            dispatcher, opciones globales, trazas y reporte                       │
│   ops/*.sh            operaciones (build, test, sonar, package, publish...)                 │
│   lib/core,cli,...    logging, errores, máscaras, parámetros, contexto, AWS                 │
│   lib/providers/*.sh  proveedores de CI: github, local                                      │
│   lib/tech/*.sh       tecnologías: maven, gradle, dotnet, node, php, generic                │
│   lib/targets/*.sh    destinos: github, npmjs, codeartifact, s3, ghcr, ecr, eks, ecs, ec2   │
│   charts/app          chart Helm corporativo                                                │
└─────────────────────────────────────────────────────────────────────────────────────────────┘
```

### Los workflows reutilizables

[`project.yml`](../.github/workflows/project.yml) es el pipeline de un proyecto:
- **siempre:** `test` y `package`;
- **en la rama por defecto y en los tags:** `publish`;
- **con la entrada `deploy`:** un job `deploy` en su environment.

[`projects.yml`](../.github/workflows/projects.yml) prepara los proyectos de un repositorio con un comando suyo, que deja el manifiesto `.cicd/projects.json`. Después llama a `project.yml` por cada proyecto, en paralelo, cada uno en su imagen. [`release.yml`](../.github/workflows/release.yml) hace la release manual.

Usan la action `@v1` y le pasan su propia referencia (`job.workflow_ref`) como `toolkit-ref`. Así el toolkit y las imágenes son los de la versión con la que se llama al workflow ([ADR-0008](adr/0008-workflows-reutilizables.md)).

### La action

[`actions/cicd/action.yml`](../actions/cicd/action.yml) es una composite action:

1. Resuelve la imagen ([`resolve-image.sh`](../actions/cicd/resolve-image.sh)):
   - `image: java:25` más la referencia con la que se usa la action (`@v1`), o `toolkit-ref` si se da → `ghcr.io/eagerminds/cicd-java:25-1`;
   - un tag de desarrollo (`@v1.5.0-dev.12`) → `cicd-java:25-1.5.0-dev.12`;
   - una rama o un SHA → el canal `cicd-java:25-dev`;
   - `image: auto` → la toolchain del `.tool-versions` del proyecto, o `base` si no lo tiene.

   Acepta también una referencia completa de imagen.
2. Restaura la caché de dependencias (`actions/cache`) en `$RUNNER_TEMP/cicd-cache`.
3. Ejecuta `docker run` de la imagen con el workspace y `$RUNNER_TEMP` montados en las mismas
   rutas (así funcionan `GITHUB_OUTPUT`, `GITHUB_STEP_SUMMARY` y el estado `.cicd/`), el socket de
   Docker del runner, las cachés y las variables de CI, AWS, Sonar y `CICD_*` pasadas por nombre.
4. Expone la versión calculada como salida `version`.

### Flujo de una operación

1. `cicd` carga librerías y la operación.
2. La operación parsea parámetros: **flag > variable de entorno > valor por defecto**, y los valida (enumerados, formatos, ficheros, nombres AWS).
3. `op_begin` detecta el proveedor (`github` o `local`), rellena el contexto `CTX_*` (repositorio, ref, commit, PR, build, actor, URL), resuelve el directorio de proyecto (monorepos) e imprime la cabecera de trazabilidad.
4. Se detecta la tecnología (o se fuerza con `--tech`) y se calcula la versión.
5. Se ejecuta la lógica. Los comandos que cambian estado externo pasan por `run_mut` (respetan `--dry-run`); todos se imprimen con los secretos enmascarados.
6. Al salir (éxito o error) se escribe un informe JSON en `.cicd/reports/`, un resumen con duración y código de salida, y una línea en el resumen del job del proveedor.

### Adaptadores de proveedor

```
provider_<p>_detect          ¿se ejecuta en este proveedor?
provider_<p>_context         rellena CTX_* (repositorio, ref, PR, build, actor, URL…)
provider_<p>_oidc_token AUD  token OIDC para una audiencia (AWS: sts.amazonaws.com)
provider_<p>_oidc_hint       cómo habilitar OIDC en ese proveedor
provider_<p>_summary LÍNEA   resumen visible de la ejecución
```

`local` (git, sin OIDC) es el último recurso; `CICD_PROVIDER` fuerza uno.

### Adaptadores de tecnología

Interfaz (todas las funciones son opcionales salvo `detect`; si una operación no está soportada se informa claramente):

```
tech_<t>_detect             tech_<t>_version_source (descriptor|tag)
tech_<t>_version_get/_set   tech_<t>_dev_suffix
tech_<t>_build/_test/_package/_sonar
tech_<t>_publish_codeartifact REPO
tech_<t>_publish_github     tech_<t>_publish_npmjs (node)
tech_<t>_install            (cicd install; sin ella, los artefactos de package)
tech_<t>_ca_resolution      (dependencias privadas desde CodeArtifact)
```

Añadir una tecnología (p. ej. Ruby) = añadir `lib/tech/ruby.sh`, incluirla en `CICD_TECHS`
y una entrada en la matriz de imágenes. Las operaciones no cambian. `python.sh`, `swift.sh` y `make.sh`
son ejemplos recientes (las apps de Xcode corren en modo nativo, sin imagen:
[ADR-0005](adr/0005-modo-nativo.md)); `make` reutiliza las funciones de versión y empaquetado de
`generic`.

### Destinos

Cada destino de publicación/despliegue es un fichero en `lib/targets/` con sus parámetros en
`lib/deploy-params.sh` (despliegues) u `ops/publish.sh` (publicación). `deploy` y `rollback`
comparten parámetros, de modo que un rollback usa exactamente la misma configuración (variables
del entorno de GitHub) que el despliegue.

## Decisiones (ADR)

- [ADR-0001 — Una action que ejecuta el toolkit en imágenes runner](adr/0001-imagenes-runner.md)
- [ADR-0002 — Modelo de versiones](adr/0002-modelo-versiones.md)
- [ADR-0003 — Autenticación AWS con OIDC](adr/0003-oidc.md)
- [ADR-0004 — GitHub primero; proveedores como adaptadores](adr/0004-github-primero.md)
- [ADR-0005 — Modo nativo para toolchains que no corren en contenedores](adr/0005-modo-nativo.md)
- [ADR-0006 — Firma y notarización de apps macOS](adr/0006-firma-macos.md)
- [ADR-0007 — Visibilidad de cicd y de los proyectos](adr/0007-visibilidad.md)
- [ADR-0008 — Workflows reutilizables](adr/0008-workflows-reutilizables.md)

## Estado compartido entre jobs

Cada job arranca en un runner limpio. El toolkit deja su estado en `.cicd/` (dentro del
directorio del proyecto); los pasos del mismo job lo comparten sin más, y entre jobs se comparte
con `actions/upload-artifact` (`include-hidden-files: true`) y `actions/download-artifact`:

| Fichero | Lo escribe | Lo usa |
|---|---|---|
| `.cicd/version.env` | cualquier operación que calcula versión | pasos posteriores (misma versión aunque la imagen no tenga el toolchain) y la salida `version` de la action |
| `.cicd/artifacts/` + `MANIFEST` | `package` | `publish`, `deploy s3/ec2`, `docker build` |
| `.cicd/image.env` (`image.tar` con `--save`) | `package docker` | `publish ecr\|ghcr` |
| `.cicd/publish-ecr.env`, `.cicd/publish-ghcr.env` | `publish ecr\|ghcr` | `deploy eks/ecs` (repositorio de imagen) |
| `.cicd/reports/*.json` | todas | trazabilidad / auditoría |
| `.cicd/release.env` | `release` | pasos posteriores |
