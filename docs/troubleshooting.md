# Resolución de problemas

## Primeros pasos

1. Lee la cabecera de la operación (toolkit, proveedor, repo, ref, commit, build, entorno) y el
   resumen final (`✔ … completed` / `✘ … failed (exit N)`). El resultado de cada operación aparece
   también en el resumen del job de GitHub.
2. Añade un paso `run: info`: tecnología detectada, versiones y variables `CICD_*`.
3. Repite con `--debug` (`run: deploy eks --debug`). Para operaciones que cambian algo,
   `--dry-run` muestra qué se haría.
4. Reproduce en local con la misma imagen:
   `docker run --rm -v "$PWD:/workspace" ghcr.io/eagerminds/cicd-<tecnología>:<toolchain>-1 cicd <operación>`.
5. Guarda los informes: `actions/upload-artifact` de `.cicd/reports/` (`include-hidden-files: true`).

## Códigos de salida

| Código | Significado | Qué revisar |
|---|---|---|
| `0` | Éxito | — |
| `1` | Falló un comando o paso (build, tests, push, despliegue…) | La línea `Command failed … at <fichero>:<línea>` y la salida de la herramienta |
| `2` | Parámetros inválidos o ausentes | El mensaje indica el flag y la variable equivalente; `cicd <op> --help` |
| `3` | Precondición no cumplida (herramienta, fichero, rama, credenciales, Docker…) | El mensaje indica cómo resolverlo |

## Errores frecuentes

| Mensaje | Causa / solución |
|---|---|
| `Could not get an OIDC token from GitHub Actions` / `Add 'permissions: id-token: write' to the job` | El job no tiene `permissions: id-token: write` (o es una PR de un fork, que no recibe token) |
| `AWS authentication failed (check the role trust policy…)` | El `sub` del token no coincide con la trust policy del rol: repositorio, rama o `environment` ([seguridad.md](seguridad.md)) |
| `Missing required parameter: --environment …` | Falta la entrada `environment` de la action en el job de despliegue |
| `Environment 'production' is protected: only release versions…` | Despliegue a producción fuera de una ejecución de tag. Usa el tag o `--version X.Y.Z` |
| `Docker engine not reachable…` | Se desactivó `docker` en la action, o en local falta `-v /var/run/docker.sock:/var/run/docker.sock` |
| `No image built in this job. Run 'cicd package docker' first` | `publish ecr\|ghcr` en otro job: usa `package docker --save` y comparte `.cicd/` con upload/download-artifact |
| `Missing required parameter: CICD_GITHUB_PACKAGES_TOKEN …` | Se vació la entrada `github-packages-token` de la action; por defecto pasa el token del job |
| `Unable to resolve action eagerminds/ci-cd…` | El nombre de la action o su versión no existen (`unable to find version`: p. ej. `@v1` antes de la primera release, que lo crea `images.yml`) |
| `Cannot pull ghcr.io/eagerminds/cicd-…` | El tag no existe (versión de la action sin imágenes publicadas) o la imagen es nueva y aún es privada: hazla pública ([visibilidad](actualizacion.md#visibilidad-del-repositorio-y-de-las-imágenes)) |
| `403` al publicar en GitHub Packages o GHCR | Comprueba `packages: write` y el acceso de escritura al paquete. |
| `Creating the release … failed (HTTP 403)` | El job que publica la GitHub Release necesita `permissions: contents: write`. |
| `GitHub Releases are published from tag pipelines` | `publish github` de una tecnología sin GitHub Packages solo corre en tags: condiciona el job con `if: startsWith(github.ref, 'refs/tags/v')`. |
| `GitHub Packages only accepts npm packages in the scope of the owner` | Renombra el paquete a `@<owner>/<nombre>` |
| `Missing required parameter: NPM_TOKEN …` | Define el secreto `NPM_TOKEN` y pásalo con `env:` |
| `Release tag vX does not match the project version Y` | Se creó un tag a mano. Bórralo y usa `cicd release` |
| `Branch 'x' moved on origin…` | Hubo commits durante la ejecución; relanza la release |
| La release crea el tag pero no se lanza la build de tag | Se empujó con el `GITHUB_TOKEN`: pasa el token de la GitHub App en `CICD_GIT_TOKEN` y en `actions/checkout` |
| `Refusing to publish final version … outside a release tag pipeline` | Maven/Gradle sin `-SNAPSHOT` en una rama |
| `Publishing from pull request pipelines is disabled` | Publicación en PR; habilita con `CICD_PUBLISH_ALLOW_PR=true` si es intencionado |
| Sonar no asocia la rama o avisa de historial incompleto | `actions/checkout` con `fetch-depth: 0` |
| `Operation 'X' is not supported for technology 'Y'` | Esa tecnología no implementa la operación; usa `--command` o pide una mejora del toolkit |
| `ECS deployment did not complete successfully` | Revisa los eventos del servicio; el circuit breaker puede haber revertido |
| Tests de Angular no arrancan Chrome | Usa la imagen `node:<v>-browsers` (p. ej. `image: 'node:26-browsers'`) |
| `Invalid image …` / `Invalid image reference …` en la action | `image` debe ser `<tecnología>[:<toolchain>]` o una referencia completa de imagen |

## Informe de ejecución

Cada operación escribe `.cicd/reports/<timestamp>-<operación>[-<destino>].json`:

```json
{
  "operation": "deploy", "target": "eks", "status": "success", "exit_code": 0,
  "duration_seconds": 84, "toolkit_version": "1.0.0", "provider": "github",
  "repository": "eagerminds/pagos-api", "commit": "3f2a9c1…", "branch": "", "tag": "v1.4.0",
  "build_number": "57", "run_id": "9123456789", "run_attempt": "1",
  "pipeline_url": "https://github.com/eagerminds/pagos-api/actions/runs/9123456789",
  "triggered_by": "octocat", "environment": "production",
  "details": { "version": "1.4.0", "image": "…/pagos-api:1.4.0", "helm_revision": "12", "cluster": "eagerminds-prod" }
}
```

## Soporte

Abre una incidencia en este repositorio con: enlace a la ejecución, versión de la action y el
informe JSON.
