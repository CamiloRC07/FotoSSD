# FotoSSD — guía para Claude Code

App iOS personal (SwiftUI) que copia fotos originales de la fototeca del iPhone (+ el video de las Live Photos) a un SSD externo USB-C, por álbumes, con jobs encolados, verificación SHA-256 y reanudación segura. **Lenta pero confiable.**

- Especificación completa (fuente de verdad del diseño): [docs/SPEC-fotossd.md](docs/SPEC-fotossd.md)
- Instalación y prueba sin pagar: [docs/GUIA-app-iphone-sin-pagar.md](docs/GUIA-app-iphone-sin-pagar.md)
- Detalles personales del entorno de pruebas: `CLAUDE.local.md` y `.env` (gitignored; **nunca** copiarlos a archivos versionados).

## Datos fijos
- Nombre: **FotoSSD**. Bundle ID: **`cl.fotossd.app`** — fijo, **no cambiarlo nunca**. Tarea iOS 26: `cl.fotossd.app.copyqueue` (construirla en runtime desde `Bundle.main.bundleIdentifier`).
- iOS mínimo **18.0**, solo iPhone. Swift 6 toolchain con **modo de lenguaje Swift 5 + strict concurrency `targeted`**.
- Dependencia: GRDB 7.x (SPM). Tests con Swift Testing.
- Repo **público**: no commitear datos personales, Apple IDs, UDIDs, ni nada de `.env`.

## Reglas de trabajo
- Las decisiones de diseño de la spec ya están tomadas: **respetarlas**.
- Ante cualquier decisión de diseño que no esté en la spec: **preguntar al usuario antes de implementar. No asumir.**
- Lo marcado **[VERIFICAR]** en la spec se confirma en la documentación de Apple antes de usarlo.
- **UI en español**; identificadores y comentarios del código **en inglés**.
- **No commitear `.xcodeproj`**: se genera con XcodeGen desde `project.yml`.
- Avanzar hito a hito (spec §17). No empezar el siguiente hasta que el usuario confirme en su iPhone.

## Entorno y ciclo de build (restricciones duras)
- El usuario trabaja en **Windows, sin Mac ni Xcode**: no se puede compilar ni ejecutar localmente.
- Única vía de compilar y testear: **GitHub Actions** (`macos-26`, workflow `build-ipa` en `.github/workflows/build.yml`). Corre en push a `main`, tags `v*`, PR y manual.
  - Lanzar: `gh workflow run build-ipa --ref main` · seguir: `gh run watch <id>` · errores: `gh run view <id> --log-failed` · artefacto: `gh run download <id>`.
- Revisar el código con cuidado antes de cada push y agrupar cambios: cada ida y vuelta a CI cuesta minutos.
- Simulador de CI: **iPhone 17 Pro** (la imagen `macos-26` no trae "iPhone 16 Pro"). Comprobar con `xcrun simctl list devices available` si cambia la imagen.
- El `.ipa` sale **sin firmar**; el usuario lo firma e instala con Sideloadly y un Apple ID gratis (perfil de 7 días, sin capabilities de pago, sin extensiones).
- Sin depurador: el diagnóstico en el dispositivo depende del logging propio de la app (spec §14).

## Estructura
```
project.yml                 XcodeGen (versión inyectable: CURRENT_PROJECT_VERSION=github.run_number)
FotoSSD/App                 entrada de la app, AppInfo
FotoSSD/Features/{Albums,Queue,More}
FotoSSD/Core/{Photos,Destination,Manifest,Engine,Execution,Persistence,Notifications,Logging}
FotoSSD/Theme               tokens que mapean 1:1 la base CSS (pendiente)
FotoSSD/Resources/Info.plist
FotoSSDTests/
docs/
```
Las carpetas vacías llevan `.gitkeep` (excluido de las fuentes en `project.yml`).

## Estado de los hitos
- **M0** (app mínima + CI + `.ipa` + instalación con Sideloadly): en curso.
- M1–M6: ver spec §17.

## Decisiones pendientes (spec §19)
Zona horaria del nombre de archivo, RAW+JPEG, reordenar la cola, base CSS. Preguntar antes del hito que las necesite.
