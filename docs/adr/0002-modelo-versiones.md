# ADR-0002 — Modelo de versiones

**Estado:** aceptada

## Decisión

- La **versión del proyecto** vive donde dicta su tecnología (pom.xml, gradle.properties,
  package.json, Directory.Build.props/.csproj, composer.json) o, si la convención es no
  declararla (Composer, proyectos genéricos), en los **tags git** `v<versión>`.
- Una **build de release** es la disparada por un tag `v<versión>`. El tag solo lo crea
  `cicd release`, que además valida que la versión del descriptor coincide con el tag.
- Toda build que no es release genera una **versión de desarrollo única**
  `<siguiente-versión>-dev.<build>` (p. ej. `1.4.1-dev.57`), válida en SemVer, NuGet, npm y como
  tag Docker; en Python, su equivalente PEP 440 `1.4.1.dev57`. `<siguiente-versión>` es la release
  que prepara la build. Maven/Gradle publican sus `-SNAPSHOT` nativos.
- Los **canales** son etiquetas móviles que apuntan a la última versión de desarrollo (`dev`) o de
  release (`latest`) en npm y Docker. Nunca se despliega un canal, y el hotfix de una línea
  anterior no mueve `latest`.
- cicd sigue el mismo modelo: cada merge a `main` publica las imágenes `<toolchain>-X.Y.Z-dev.N` y
  el tag git `vX.Y.Z-dev.N`, que fija esa versión de desarrollo de la action.
- Los entornos protegidos (producción) solo aceptan versiones finales.

## Motivos

- Respeta las convenciones de cada ecosistema (Maven SNAPSHOT, npm sin versión de desarrollo,
  Composer por tags…).
- Artefactos inmutables y trazables: nunca se sobrescribe un tag/versión. Los registros que no
  permiten republicar una versión (npm, NuGet, PyPI, GitHub Packages) necesitan una versión
  distinta por build.
- Orden correcto: con `dev.<build>`, SemVer compara el número de build como número. Un sufijo
  con el sha, como `-b<build>.<sha7>`, lo compararía como texto (`b100` < `b57`) y daría una versión
  inválida cuando el sha abreviado fueran solo dígitos con un cero delante. El commit queda en el tag
  de imagen `sha-<commit>`, en las etiquetas OCI y en la anotación de los tags.
- La promoción a producción usa exactamente el artefacto release construido desde el tag.

Detalle de uso: [versionado.md](../versionado.md).
