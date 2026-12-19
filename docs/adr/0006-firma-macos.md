# ADR-0006 — Firma y notarización de apps macOS

**Estado:** aceptada

## Contexto

Las apps de escritorio macOS que se distribuyen fuera de la Mac App Store deben estar firmadas con
un certificado *Developer ID Application*, con *hardened runtime* y sello de tiempo, y notarizadas
por Apple. Si no, Gatekeeper las bloquea. Firmar exige la clave privada del certificado del equipo,
y notarizar exige credenciales de App Store Connect. Las dos son secretos de alto valor: con ellos
se puede publicar software en nombre de la compañía.

## Decisión

- Los secretos (`CICD_APPLE_CERTIFICATE_P12` y su contraseña, la clave de API de App Store
  Connect y, si hacen falta, los perfiles de aprovisionamiento) se guardan como **secretos de un
  entorno de GitHub** (p. ej. `apple-signing`), restringido a `main` y a los tags `v*`. Nunca son
  secretos de repositorio ni llegan a las pull requests.
- Solo `cicd package` firma de verdad. `build` y `test` firman *ad hoc* aunque el certificado esté
  disponible.
- El certificado se importa en un **keychain temporal** con contraseña aleatoria y vive solo durante
  la operación. Al salir, el toolkit borra el keychain, la clave de API y los perfiles, y restaura la
  lista de keychains (en los runners autohospedados no queda nada). Los ficheros temporales van a un
  directorio privado de la ejecución, que se elimina entero.
- Para notarizar se prefiere la **clave de API de App Store Connect** con rol *Developer* frente al
  Apple ID con contraseña de aplicación: se revoca sin tocar ninguna cuenta personal y no depende de
  una persona.
- El archive se firma con *Developer ID* y *hardened runtime*, y después se exporta con
  `xcodebuild -exportArchive` (método `developer-id`), que pone el sello de tiempo. Se notariza el
  contenedor que se distribuye (DMG o zip) y se graba el ticket (*staple*) en la app y en el DMG.
- Una notarización rechazada hace fallar la operación y muestra el log de Apple.

## Consecuencias

- Los valores sensibles no aparecen en los logs: se enmascaran en los comandos, y `cicd info` los
  oculta.
- Quien puede ejecutar el job del entorno `apple-signing` puede firmar: las reglas del entorno
  (ramas, revisores) son el control de acceso.
- El certificado *Developer ID* caduca a los 5 años y la clave de API se puede revocar: renovarlos
  solo exige actualizar los secretos.
- Las apps con *capabilities* que exigen perfil (iCloud, notificaciones push…) necesitan los perfiles
  o la firma del propio proyecto (`CICD_XCODE_SIGNING=project`).
