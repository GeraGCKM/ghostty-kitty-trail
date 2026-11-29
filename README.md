# Ghostty Kitty Trail

Estela nativa para Ghostty con un núcleo Zig compartido por AppKit y GTK.
La base de los parches es **Ghostty v1.4.0**. Los destinos de CI son macOS
ARM64 y Linux x86_64. El archivo histórico `ghostty-v1.4.0-linux` contiene
Ghostty GTK y antecede a la integración gráfica de la estela.

## Configuración

Agrega estas opciones al archivo de configuración de Ghostty y recárgalo.

```ini
cursor_trail = 1
cursor_trail_decay = 0.1 0.4
cursor_trail_start_threshold = 2
cursor_trail_color = none
```

| Opción | Comportamiento |
| --- | --- |
| `cursor_trail` | Permanencia mínima en el destino, en milisegundos. El valor predeterminado es `0` y desactiva la estela. |
| `cursor_trail_decay` | Decaimiento rápido y lento, en segundos. Cada valor es el tiempo en el que la distancia restante se reduce a 1/1024 con ese decaimiento constante. |
| `cursor_trail_start_threshold` | Umbral en celdas. Admite un valor común o dos valores `X Y`. Superar cualquiera de los dos ejes inicia la estela. El cambio de panel evita el filtro y `0 0` lo desactiva. |
| `cursor_trail_color` | Color hexadecimal, nombre de color o `none` para usar el color resuelto del cursor. |

Se conservan los nombres con guiones bajos para las configuraciones
existentes. Ghostty rechaza decaimientos no positivos o no finitos y valores
fuera del rango de sus enteros de configuración. Si el decaimiento lento es
menor que el rápido, se ajusta al rápido.

## Implementación

El renderizador genérico toma posición, geometría y color del glifo que ya
usa para el cursor y publica únicamente cambios por el buzón existente de
la superficie. En GTK, la ventana acepta muestras del panel activo y las
transforma a sus coordenadas de composición con el mismo ajuste de píxel
que usa `RenderSurface` para la textura de la terminal.

`modules/animation.zig` conserva las cuatro esquinas y el destino pendiente.
Calcula la alineación de cada esquina en coordenadas normalizadas, interpola
su decaimiento entre el lento y el rápido y aplica el paso
`1 - exp2(-10 * dt / decay)`. Se detiene cuando las separaciones son menores
a medio píxel físico en ambos ejes. La opacidad cae al ocultar el cursor con
DECTCEM. El parpadeo del cursor conserva la geometría para el cálculo.

`modules/CursorTrailGtk.zig` mantiene el estado por ventana GTK. El destino
puede saltar entre paneles y pestañas visibles de esa ventana. Un timeout
de un solo disparo cubre la permanencia cuando el efecto está inactivo.
Durante la estela, un callback del reloj de cuadros pide nuevos snapshots
hasta dibujar el cuadro que la elimina. Al cambiar de ventana, perder el
foco o suspenderla, se retiran los callbacks correspondientes. AppKit sigue
usando la composición de `CursorTrailView.swift` y su reloj de pantalla.

Se eligió componer después de las texturas de Ghostty porque cada panel tiene
su propio renderizador. Integrar el cuadrilátero allí habría exigido coordinar
varios renderizadores y adjuntar geometría gráfica a cada backend para
cruzar los bordes de un panel. El snapshot GTK compone el par de triángulos,
recorta la pestaña y excluye el rectángulo del cursor. La asignación del nodo
Cairo se acota al área de los triángulos en cuadros activos. El reloj GTK no
pide a Ghostty reconstruir celdas ni repintar la textura de la terminal para
avanzar la estela.

### Correspondencia con Kitty

| Punto | Adaptación |
| --- | --- |
| Movimiento y tiempo | Kitty consulta el tiempo del último movimiento ordenado por el cliente VT. Aquí empieza la permanencia al observar un cambio de rectángulo en la muestra de Ghostty. La cadencia del renderizador y la entrega del buzón pueden cambiar el instante de arranque. |
| Forma y celdas anchas | Kitty calcula los bordes con sus dimensiones de celda y grosores configurados. Ghostty toma el glifo ya resuelto, incluyendo barra, subrayado y ancho doble, para alinearlo con el cursor real de Ghostty. |
| Pestañas y paneles | Kitty copia la estela de la pestaña anterior dentro de la misma ventana al seleccionar otra. GTK conserva las esquinas de la ventana y descarta el destino pendiente al cambiar de pestaña. AppKit conserva su comportamiento previo por contenedor. |
| Recorte y color | Kitty enmascara su rectángulo destino. GTK excluye el rectángulo actual transmitido por el renderizador durante la espera y compone en GTK. También multiplica la opacidad del efecto por `cursor-opacity`. |
| Cambios de escena | Los cambios de geometría de GTK reinician el estado para evitar una estela de redimensionamiento. Scrollback sin cursor, IME activo y entrada de contraseñas suspenden la estela y eliminan la geometría previa. Ghostty ya suspende el muestreo al procesar salida sincronizada. |
| Historial y shaders | Kitty exporta historial y geometría anterior a sus shaders personalizados. La integración implementa la estela nativa y sus cuatro opciones de configuración. |

Las pruebas Zig comparan el desplazamiento horizontal de las esquinas con
la fórmula de Kitty, verifican una trayectoria diagonal contra el C original y cubren opacidad, permanencia, cambio de superficie,
umbral y terminación a escala fraccional. La implementación de referencia es
[cursor_trail.c](https://github.com/kovidgoyal/kitty/blob/dd4ac51ad2f52a7859b41240e7f887010bf4210d/kitty/cursor_trail.c).
La composición y las transiciones se pueden consultar en
[trail.slang](https://github.com/kovidgoyal/kitty/blob/dd4ac51ad2f52a7859b41240e7f887010bf4210d/kitty/shaders/trail.slang)
y [child-monitor.c](https://github.com/kovidgoyal/kitty/blob/dd4ac51ad2f52a7859b41240e7f887010bf4210d/kitty/child-monitor.c).

## Compilar e instalar

Los scripts esperan Bash, curl, minisign y Git. Instala Zig en la versión
indicada por `minimum_zig_version` en `build.zig.zon` (0.17.0 para v1.4.0).
En Linux instala GTK 4, libadwaita 1.7 o superior, EGL, Wayland, X11,
gettext y gtk4-layer-shell con sus archivos de desarrollo. Arch y CachyOS
incluyen esos archivos en los paquetes de las bibliotecas. Consulta las
[dependencias y opciones de Ghostty](https://ghostty.org/docs/install/build).

```bash
bash fetch-upstream.sh v1.4.0 upstream
bash install-module.sh upstream gtk
cd upstream
zig test src/renderer/CursorTrail.zig
zig build -Dapp-runtime=gtk -Dcpu=baseline -Doptimize=ReleaseFast \
  -Demit-docs=false -fsys=gtk4-layer-shell -Dversion-string="$(cat VERSION)" \
  --prefix "$PWD/zig-out"
```

Puedes ejecutar el binario como `./zig-out/bin/ghostty`. Para instalarlo
bajo tu usuario, usa `--prefix "$HOME/.local"` y comprueba que
`$HOME/.local/bin` esté en el `PATH` de la sesión. El prefijo conserva
`bin/`, `share/`, terminfo, el lanzador y los iconos. Mantén una sola
instalación de Ghostty con prioridad en el `PATH` para que el lanzador
encuentre el ejecutable deseado. Tu configuración sigue en el directorio
habitual de Ghostty.

Para un paquete administrado por pacman, parte del
[PKGBUILD de Ghostty en Arch](https://gitlab.archlinux.org/archlinux/packaging/packages/ghostty).
Agrega el módulo a las fuentes verificadas y ejecuta `install-module.sh`
en `prepare()` antes de compilar. Conserva `package()` y la instalación a
`$pkgdir` de Arch. Compilar en CachyOS evita depender del ABI de otra
distribución. Los tar.gz de Ubuntu 26.04 son un prefijo reubicable y requieren
versiones compatibles de glibc, GTK y las demás bibliotecas del sistema.
El ELF x86_64 verificado para v1.4.0 requiere símbolos de **glibc 2.43**.
Puedes comprobar cada binario con `ldd` y
`readelf --version-info bin/ghostty`, y los recursos con
`TERMINFO="$PWD/share/terminfo" infocmp xterm-ghostty`.

Para macOS, ejecuta el instalador con `macos` en lugar de `gtk`. Con Xcode,
gettext y Zig, ejecuta `zig build -Doptimize=ReleaseFast -Dxcframework-target=native -Dversion-string="$(cat VERSION)"`
dentro de la fuente preparada. El resultado es `zig-out/Ghostty.app`.

## CI, comprobaciones y actualizaciones

Los workflows resuelven tags estables y aceptan un tag explícito desde
`workflow_dispatch`. Verifican la firma Minisign de la fuente oficial,
leen la versión de Zig y comprueban por separado el parche común y el de
cada plataforma antes de aplicarlos. Un cambio de contexto en Ghostty
produce un error que identifica el parche y el hunk. Ajusta únicamente el
punto de integración afectado y ejecuta de nuevo las verificaciones de
ambas plataformas con el tag en cuestión.

Linux ejecuta una prueba de píxeles sobre Ghostty GTK bajo Xvfb y Openbox.
La prueba detecta el color configurado tras saltos diagonales, horizontales
y verticales con cursores de bloque, barra y subrayado. También exige cero
píxeles de estela por debajo del umbral, al asentarse y con la opción
desactivada.

```bash
xvfb-run -a -s '-screen 0 1280x900x24' dbus-run-session -- \
  bash tests/gtk-x11.sh upstream/zig-out/bin/ghostty
```

La prueba local en X11 también confirmó transiciones entre paneles y
pestañas y el apagado al recargar la configuración. En Wayland, el
compositor Weston 14.0.2 anidado mostró la estela a escala 1 y a escala 2
con fondo transparente. El entorno local usó un socket Wayland heredado
y un adaptador de prueba para conservar el entorno POSIX cuando libwayland
consume `WAYLAND_SOCKET`.

Para repetir la comprobación en Wayland, abre dos paneles y dos pestañas con
la compilación instalada. Configura temporalmente un color distintivo, usa
`printf '\033[3;3H'; sleep 0.25; printf '\033[15;55H'; sleep 1` y prueba
`ESC [ ? 25 l` y `ESC [ ? 25 h` con `printf` para ocultar y restaurar el
cursor. Repite con Vim, tmux, caracteres de ancho doble, IME, zoom de fuente
y scrollback. Cambia de monitor durante una animación, redimensiona, deja la
ventana oculta, recarga con `cursor_trail = 0` y comprueba la desaparición.
Estos casos y el rendimiento con AMD a 165 Hz requieren
validación en el equipo de destino.

### Rendimiento medido

Ghostty v1.4.0 oficial y modificado se compilaron con Zig 0.17.0 y
`ReleaseFast` en Debian 13, con las mismas bibliotecas y opciones para
ambas variantes. Los números son CPU del proceso como porcentaje de un
núcleo, a partir de `utime + stime` en muestras de ocho segundos.
La pantalla era Xvfb y la presentación usaba Mesa por software.

| Escenario | CPU de un núcleo |
| --- | ---: |
| Oficial en reposo | 5.87–7.12 % |
| Modificado, estela desactivada, en reposo | 6.12–6.74 % |
| Modificado, estela habilitada, en reposo | 5.37–6.50 % |
| Oficial, con saltos repetidos | 50.23–51.23 % |
| Modificado, estela desactivada, con saltos repetidos | 50.48 % |
| Modificado, estela habilitada, con saltos repetidos | 66.10–67.84 % |

Los rangos son dos corridas. La variante desactivada con movimiento se
midió una vez. La secuencia alternó `printf '\033[15;55H'` y
`printf '\033[3;3H'` con `sleep 0.052` entre cada salto. El coste de la
composición activa se distingue en el entorno por software. Para medir
en hardware, conserva la misma resolución, frecuencia y backend entre
las variantes y registra CPU con `pidstat -p PID 1 20` y cuadros con
GTK/Sysprof.

Las compilaciones publicables se verifican antes de subirlas desde
`main`. Cada revisión tiene su propio binario, archivo fuente y checksum
SHA-256. Una incompatibilidad de upstream conserva las compilaciones
anteriores. Los destinos adicionales ARM64 Linux e Intel macOS requieren
ejecutar sus propias pruebas de compilación y composición.

## Licencias

Ghostty conserva su aviso MIT. El núcleo adapta la lógica de Kitty de
Kovid Goyal y colaboradores, distribuida bajo GPLv3. Las compilaciones
combinadas se distribuyen bajo GPLv3, con el texto en [COPYING](COPYING)
y la fuente de cada compilación junto con el binario. Los componentes de
upstream conservan sus avisos y sus licencias respectivas.
