set +e
# Sourced by every cloud_proof run (user, 2026-12-09: recipes must finish in one go).
# $OUT is the artifact folder (uploaded even on failure), $ROOT the repo root.
export OUT="$PWD/out" ROOT="$PWD"
mkdir -p "$OUT"
fault() { echo "RECIPE FAULT: $*"; }

# with_base CMD...: run CMD with the fix reversed (source files only, new tests stay),
# then restore the fix. Needs --base-ref at start (writes .github/heavy/base.patch).
with_base() {
  if [ ! -s .github/heavy/base.patch ]; then fault "with_base used but no base patch (start with --base-ref)"; return 99; fi
  if ! git apply -R .github/heavy/base.patch; then fault "base patch does not reverse-apply"; return 99; fi
  "$@"; local rc=$?
  git apply .github/heavy/base.patch || fault "could not restore the fix after the base run"
  return $rc
}

# failing_tests FILE: print the names of failing tests from a pytest, go or cargo log
failing_tests() {
  sed 's/\x1b\[[0-9;]*m//g' "$1" | grep -hE '^(FAILED |--- FAIL|FAIL\s|test .* FAILED)' | sed 's/ - .*//' | sort -u
}


X=krakenfutures
npm ci --include=dev --no-audit --no-fund > "$OUT/npm.txt" 2>&1 || { tail -20 "$OUT/npm.txt"; fault "npm ci"; exit 1; }
export PATH="$PWD/node_modules/.bin:$PATH"
step() { echo "== $*"; "$@" > "$OUT/step.txt" 2>&1; local rc=$?; tail -n 25 "$OUT/step.txt"; if [ $rc -ne 0 ]; then echo "STEP FAILED ($rc): $*"; tail -n 150 "$OUT/step.txt"; exit $rc; fi; }
case $SHARD_INDEX in
0) PY=$(ls -d /opt/hostedtoolcache/Python/3.12.*/x64/bin 2>/dev/null | tail -1); [ -n "$PY" ] || { fault "no python 3.12"; exit 1; }; export PATH="$PY:$PATH"; python3 --version
   step python3 -m pip install -r build/ci-requirements.txt
   step npm run pre-transpile-py; step npm run transpileRest --python $X; step npm run transpileWs --python $X
   step npm run ws-tests-py -- $X; step npm run request-py-async -- $X; cp python/ccxt/pro/$X.py "$OUT/"
   cat > /tmp/live.py <<'P'
import asyncio, sys, time
sys.path.insert(0, 'python')
import ccxt.pro as c
async def main():
    ex = c.krakenfutures(); n = {}
    await ex.load_markets(); end = time.time() + 70
    async def loop(k, f):
        while time.time() < end:
            r = await f(); n[k] = n.get(k, 0) + 1
            if k == 'book': assert len(r['bids']) == 10 and len(r['asks']) == 10 and r['bids'][0][0] < r['asks'][0][0], r
            if k == 'five': assert len(r['bids']) == 5 and len(r['asks']) == 5 and r['bids'][0][0] < r['asks'][0][0], r
    await asyncio.wait_for(asyncio.gather(loop('ticker', lambda: ex.watch_ticker('BTC/USD:USD')), loop('bidask', lambda: ex.watch_bids_asks(['BTC/USD:USD'])), loop('book', lambda: ex.watch_order_book('BTC/USD:USD', 10)), loop('trades', lambda: ex.watch_trades('BTC/USD:USD')), loop('five', lambda: ex.watch_order_book('ETH/USD:USD', 5))), 120)
    print('LIVE PYTHON OK', n); await ex.close()
asyncio.run(main())
P
   step python3 /tmp/live.py;;
1) php --ini | head -5; D=$(php -r 'echo PHP_CONFIG_FILE_SCAN_DIR;'); printf 'zend.assertions=1\ndisplay_errors=On\n' | sudo tee "$D/99-ccxt.ini"
   step composer install --ignore-platform-reqs
   step npm run pre-transpile-php; step npm run transpileRest -- --php $X; step npm run transpileWs -- --php $X
   step npm run ws-tests-php -- $X; cp php/pro/$X.php "$OUT/";;
2) dotnet --list-sdks; curl -sSL https://dot.net/v1/dotnet-install.sh | bash -s -- --version 10.0.302 > /dev/null; export DOTNET_ROOT="$HOME/.dotnet" PATH="$HOME/.dotnet:$PATH"
   step npm run pre-transpile-cs; step npm run transpileCsSingle -- $X; step npm run transpileCsSingle -- --ws $X; step npm run buildCS
   step npm run ws-tests-cs -- $X; cp cs/ccxt/ws/exchanges/$X.cs "$OUT/" 2>/dev/null || true;;
3) step npm run pre-transpile-go; step tsx build/granular-go-build.ts $X; step tsx build/goTranspiler.ts --check-gofmt; step go build -C go ./v4/pro
   step npm run ws-tests-go -- $X; cp go/v4/pro/$X.go "$OUT/";;
4) export JAVA_HOME="$JAVA_HOME_21_X64" PATH="$JAVA_HOME_21_X64/bin:$PATH"; step npm run pre-transpile-java; step npm run transpileJavaSingle -- $X; step npm run transpileJavaSingle -- --ws $X; step npm run buildJava
   step ./java/gradlew -p java :tests:run --args="--wsTests $X";;
5) step npm run export-exchanges; step npm run emitAPI; step tsx build/granular-rust-build.ts $X; step npm run buildRust
   step npm run ws-tests-rust -- $X;;
6) step npm run pre-transpile-js; step npm run ws-tests-js -- $X; step npm run lint;;
esac
echo "ALL STEPS PASSED shard $SHARD_INDEX"
