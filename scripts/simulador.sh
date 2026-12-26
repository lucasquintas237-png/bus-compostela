#!/bin/zsh
# Compila Bus Compostela y la abre en el simulador de iPhone. En la Terminal del Mac (o de WSM):
#   curl -fsSL https://raw.githubusercontent.com/lucasquintas237-png/bus-compostela/main/scripts/simulador.sh | zsh
# No pide cuenta de Apple. Se puede repetir: baja los últimos cambios y vuelve a compilar.
set -e
D="$HOME/bus-compostela"; X="$HOME/.xcodegen-bus"
paso() { print "\n==> $*"; }

xcodebuild -version >/dev/null 2>&1 || { print "Falta Xcode, o aún no ha terminado de instalarse."; exit 1; }

paso "Bajando el proyecto"
if [[ -d "$D/.git" ]]; then git -C "$D" pull --ff-only; else git clone --depth 1 https://github.com/lucasquintas237-png/bus-compostela.git "$D"; fi

if [[ ! -x "$X/xcodegen/bin/xcodegen" ]]; then
  paso "Bajando XcodeGen (crea el proyecto de Xcode)"
  mkdir -p "$X"; curl -fL --progress-bar -o "$X/x.zip" https://github.com/yonaskolb/XcodeGen/releases/latest/download/xcodegen.zip
  unzip -oq "$X/x.zip" -d "$X"; rm "$X/x.zip"; xattr -dr com.apple.quarantine "$X" 2>/dev/null || true
fi
cd "$D/ios"; "$X/xcodegen/bin/xcodegen" --quiet

if ! xcrun simctl list runtimes | grep -q "^iOS"; then
  paso "Bajando el simulador de iOS (varios GB, solo la primera vez)"
  xcodebuild -downloadPlatform iOS -architectureVariant universal || xcodebuild -downloadPlatform iOS
fi

# se compila antes de encender el iPhone y sin apuntar a ninguno: arrancando los dos a la vez, un Mac justo de
# procesador se satura y Xcode dice que no encuentra el simulador
paso "Compilando la app (la primera vez tarda más)"
xcodebuild -project BusCompostela.xcodeproj -scheme BusCompostela -configuration Debug -sdk iphonesimulator \
  -destination "generic/platform=iOS Simulator" -derivedDataPath build/sim -quiet build \
  ARCHS="$(uname -m)" CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- ENABLE_DEBUG_DYLIB=NO

# el iPhone que ya esté encendido o, si no, el Pro (no Max) del iOS más nuevo
U=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
d = json.load(sys.stdin)["devices"]
v = lambda k: [int(x) for x in k.split("iOS-")[1].split("-")]
todos = [(v(k), x) for k in d if "iOS-" in k for x in d[k] if x["name"].startswith("iPhone")]
if not todos: sys.exit("No hay ningún iPhone en el simulador: créalo en Xcode, en Window > Devices and Simulators")
on = [x for _, x in todos if x["state"] == "Booted"]
top = max(t[0] for t in todos)
nuevos = [x for t, x in todos if t == top]
pro = [x for x in nuevos if "Pro" in x["name"] and "Max" not in x["name"]]
print((on or pro or nuevos)[-1]["udid"])')

paso "Encendiendo el iPhone (la primera vez tarda varios minutos)"
open -a Simulator 2>/dev/null || true
xcrun simctl boot "$U" 2>/dev/null || true
xcrun simctl bootstatus "$U" -b >/dev/null
xcrun simctl location "$U" set 42.8783,-8.5445 || true      # Santiago

paso "Abriendo Bus Compostela"
xcrun simctl install "$U" build/sim/Build/Products/Debug-iphonesimulator/BusCompostela.app
xcrun simctl launch "$U" app.buscompostela.ios
paso "Listo"
