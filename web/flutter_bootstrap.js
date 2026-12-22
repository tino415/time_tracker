{{flutter_js}}
{{flutter_build_config}}
let measuredPixelRatio = window.devicePixelRatio;
function remeasureIfPixelRatioChanged() {
  if (window.devicePixelRatio === measuredPixelRatio) return;
  measuredPixelRatio = window.devicePixelRatio;
  (window.visualViewport ?? window).dispatchEvent(new Event('resize'));
}
let pixelRatioQuery;
function watchPixelRatio() {
  pixelRatioQuery = matchMedia(`(resolution: ${window.devicePixelRatio}dppx)`);
  pixelRatioQuery.addEventListener(
    'change',
    () => {
      remeasureIfPixelRatioChanged();
      watchPixelRatio();
    },
    { once: true },
  );
}
_flutter.loader.load({
  serviceWorkerSettings: {
    serviceWorkerVersion: {{flutter_service_worker_version}}
  },
});
watchPixelRatio();
window.addEventListener('focus', remeasureIfPixelRatioChanged);
