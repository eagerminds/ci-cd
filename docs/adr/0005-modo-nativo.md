# ADR-0005 — Modo nativo para toolchains que no corren en contenedores

**Estado:** aceptada

## Contexto

Todo el toolkit corre en imágenes runner Linux ([ADR-0001](0001-imagenes-runner.md)): mismas
herramientas en CI y en local, versiones fijadas y nada instalado en el runner. Las aplicaciones de
escritorio macOS en Swift necesitan Xcode, que solo existe en macOS y no puede ir dentro de una
imagen Docker. Además, los runners macOS de GitHub no tienen Docker, y macOS trae bash 3.2 (el
toolkit necesita bash ≥ 4.4).

## Decisión

- La action acepta **`image: native`**: ejecuta en el propio runner, sin contenedor, el toolkit de
  la misma versión que la action (el que viene con ella). En los runners macOS instala bash ≥ 4.4
  con Homebrew si no lo encuentra.
- Las herramientas las pone el runner (Xcode, jq, AWS CLI y xcbeautify vienen en los runners macOS
  de GitHub). La versión de Xcode se fija por proyecto con `CICD_XCODE_VERSION`.
- La caché de SwiftPM (`CICD_SWIFTPM_CACHE`) se guarda con la misma `actions/cache`.
- El modo nativo es la excepción, no la norma: cualquier tecnología que corra en Linux sigue
  teniendo su imagen runner.

## Consecuencias

- Swift/Xcode (adaptador `swift`) usa las mismas operaciones, versiones, informes y artefactos que
  el resto de tecnologías.
- La reproducibilidad depende de la imagen del runner (`macos-15`, `macos-26`…) y de la versión de
  Xcode: los workflows deben fijar ambas en lugar de usar `macos-latest`.
- Coste: en un repositorio privado, el minuto macOS gasta la cuota de Actions unas 10 veces más
  rápido que el de Linux; en uno público, los runners estándar son gratuitos
  ([ADR-0007](0007-visibilidad.md)). En ambos casos, los jobs macOS hacen solo lo que exige macOS
  (hay pocos jobs macOS simultáneos). Publicar o desplegar sigue haciéndose en Linux con las
  imágenes.
- Las operaciones que necesitan Docker (`package docker`, `publish ecr|ghcr`) no están disponibles
  en modo nativo en macOS.
