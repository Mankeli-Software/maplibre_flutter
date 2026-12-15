import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:maplibre_flutter_platform_interface/maplibre_flutter_platform_interface.dart';

import 'maplibre_map_controller.dart';
import 'marker.dart';
import 'attribution_bar.dart';
import 'user_location_puck.dart';
import 'marker_overlay.dart';

/// The public map widget.
///
/// Renders a MapLibre map natively on every platform. Internally it asks the
/// registered [MapLibreFlutterPlatform] to create a map, then embeds the result
/// based on its [MapLibreRenderHandle]: a platform view on mobile/web or a
/// [Texture] on desktop. The branch is an implementation detail — callers see
/// one widget and one [MapLibreMapController].
///
/// Drive the map with a [MapLibreMapController]: construct one, pass it as
/// [controller], and call its methods once [MapLibreMapController.onReady]
/// completes. Omit [controller] and the widget creates and owns one internally.
class MapLibreMap extends StatefulWidget {
  const MapLibreMap({
    super.key,
    required this.style,
    this.controller,
    this.options = const MapOptions(),
    this.markers = const <MapLibreMarker>[],
    this.models = const <MapLibreModel>[],
    this.onTap,
    this.onStyleLoaded,
    this.gestures = const MapGestureSettings(),
    @Deprecated(
      'Use gestures: MapGestureSettings(rotateGesturesEnabled: …). '
      'Will be removed in the next minor release.',
    )
    this.rotateGesturesEnabled,
    @Deprecated(
      'Use gestures: MapGestureSettings(tiltGesturesEnabled: …). '
      'Will be removed in the next minor release.',
    )
    this.tiltGesturesEnabled,
    this.retainRuntimeStyle = false,
    this.showAttribution = true,
    this.attributionAlignment = Alignment.bottomRight,
    this.onAttributionTap,
    this.userLocation,
    this.userTrackingMode = MapUserTrackingMode.none,
    this.userLocationBuilder,
  });

  /// The MapLibre style, in any of three forms:
  ///
  /// * a **URL** — `https://demotiles.maplibre.org/style.json`;
  /// * the **document itself** as JSON — anything starting with `{`;
  /// * a **Flutter asset** — `asset://assets/styles/dark.json`, which must be
  ///   listed in your `pubspec.yaml`.
  ///
  /// Declarative — change it (e.g. via `setState`) to switch styles at runtime.
  /// This is the single source of truth for the map's style (CLAUDE.md §3).
  ///
  /// **A style load drops every source and layer added through
  /// `controller.style`**, so re-apply them from [onStyleLoaded] rather than
  /// after a delay — or set [retainRuntimeStyle] and let the widget do it.
  final String style;

  /// Flutter widgets glued to geographic points, composited above the map and
  /// kept locked to their points as the map moves (see [MapLibreMarker]).
  /// Declarative — change the list (e.g. via `setState`) to add/move/remove them.
  /// Rendered only on tiers whose renderer can project coordinates (the default
  /// `mbgl-core` tiers); ignored elsewhere.
  final List<MapLibreMarker> markers;

  /// 3D models drawn INSIDE the map engine and anchored to geographic points.
  ///
  /// Declarative — change the list (e.g. via `setState`) to add, move or remove
  /// them. Unlike [markers], which are Flutter widgets composited above the map,
  /// these are real geometry in the scene, so they depth-occlude against 3D
  /// buildings and each other.
  ///
  /// Rendered only on tiers whose renderer supports models (the default
  /// `mbgl-core` tiers); ignored elsewhere.
  ///
  /// For PER-FRAME animation (driving a model along a route) prefer the
  /// controller's `updateModel`: rebuilding the widget tree every frame to move a
  /// model is the wrong tool, and the same high-frequency reasoning is why the
  /// camera is imperative (CLAUDE.md §3 three-bucket rule).
  final List<MapLibreModel> models;

  /// Called when the map (not a marker) is tapped.
  ///
  /// Carries both the geographic point and the SCREEN point, because the screen
  /// point is what a hit test needs — without it there was no supported route
  /// from a tap to the features under it:
  ///
  /// ```dart
  /// onTap: (tap) {
  ///   final hits = controller.style.queryRenderedFeaturesAt(tap.screenPoint);
  /// }
  /// ```
  ///
  /// Only fires on tiers that can project coordinates.
  final ValueChanged<MapTapEvent>? onTap;

  /// Called each time a style finishes loading — **every** time, including
  /// after [style] changes, not just the first.
  ///
  /// This is the moment to re-apply anything added through
  /// `controller.layers`: mbgl replaces the entire layer list on a style load,
  /// so every app-added source, layer and image is dropped. Since [style] is a
  /// declarative property that can change on any rebuild, there is no other
  /// correct moment — before this existed the workaround was a hardcoded delay.
  ///
  /// Mirrors gl-js `styledata`. Only fires on tiers that report engine events
  /// ([MapLibreCapabilities.events]).
  final VoidCallback? onStyleLoaded;

  /// Which gestures the map responds to, including whether it responds to any
  /// ([MapGestureSettings.interactive]).
  ///
  /// A widget prop rather than a [MapOptions] field, per the three-bucket rule:
  /// this is mutable, declarative and low-frequency. [MapOptions] is init-only
  /// and is handed to `createMap`, so it never reaches the gesture layer, which
  /// lives entirely in the widget.
  ///
  /// Has no effect on tiers whose renderer handles its own gestures (the
  /// opt-in native-SDK and gl-js packages).
  final MapGestureSettings gestures;

  /// Whether the user can turn the map.
  @Deprecated(
    'Use gestures: MapGestureSettings(rotateGesturesEnabled: …). '
    'Will be removed in the next minor release.',
  )
  final bool? rotateGesturesEnabled;

  /// Whether the user can tilt the map.
  @Deprecated(
    'Use gestures: MapGestureSettings(tiltGesturesEnabled: …). '
    'Will be removed in the next minor release.',
  )
  final bool? tiltGesturesEnabled;

  /// [gestures], with the two deprecated props applied on top when set.
  ///
  /// They win when specified, so code written against them keeps behaving
  /// exactly as it did while the container becomes the way to say everything
  /// else. Both are null by default, which is what makes "did the caller
  /// actually ask for this?" answerable at all — with a `bool` default of true
  /// there is no way to tell a deliberate `true` from an unset one, and the
  /// deprecated prop would silently override the container forever.
  MapGestureSettings get effectiveGestures => gestures.copyWith(
    rotateGesturesEnabled: rotateGesturesEnabled,
    tiltGesturesEnabled: tiltGesturesEnabled,
  );

  /// Optional externally-owned controller for driving the map imperatively.
  ///
  /// Omit it and the widget creates and owns one (disposed when the widget is
  /// removed). When provided, **you** own it: call
  /// [MapLibreMapController.dispose] when done. One controller per map.
  final MapLibreMapController? controller;

  /// Init-only configuration (e.g. the initial camera). Changes after the first
  /// build are ignored; use the [controller] for runtime camera moves.
  final MapOptions options;

  /// Carry app-added sources and layers across a style change.
  ///
  /// Off by default, which is the behaviour of every upstream binding: mbgl
  /// drops the whole document on load, and gl-js, the Apple SDK
  /// (`MLNStyle.h:32-36`) and the Android SDK all tell you to re-add from the
  /// style-loaded event. [onStyleLoaded] is that event.
  ///
  /// Turn it on and the widget snapshots each source and layer **as it stands**
  /// just before the swap — including every `setPaintProperty`, `setFilter` and
  /// `setLayerZoomRange` applied since it was added — and re-adds them once the
  /// new style is in, before [onStyleLoaded] fires.
  ///
  /// Two things to know before you rely on it:
  ///
  /// * **Do not also re-add from [onStyleLoaded].** Both will run, the second
  ///   add fails, and the failure arrives on `controller.onError`. Pick one.
  /// * **Layers land on top** of the new document, in the order you added them.
  ///   `beforeId` is not restored, because it named a layer in the OUTGOING
  ///   document that the incoming one need not contain. If your layers have to
  ///   sit under the new basemap's labels, leave this off and place them
  ///   yourself from [onStyleLoaded], where you know what the new document has.
  ///
  /// Runtime images and 3D models are retained by the engine either way — they
  /// have no form in a style document, so nothing else could put them back.
  final bool retainRuntimeStyle;

  /// Draw the tile provider's required credit over the map. **On by default.**
  ///
  /// For most providers this is a licence condition rather than a nicety —
  /// OpenStreetMap-derived tiles are ODbL and require visible credit. Turn it
  /// off only when you are rendering the credit yourself from
  /// `controller.style.getAttributions()`, not to tidy the screen.
  final bool showAttribution;

  /// Where the credit sits over the map: the bottom right by default. Move it
  /// when your own UI covers that corner (a bottom sheet over the map), so it
  /// stays visible rather than being turned off.
  final Alignment attributionAlignment;

  /// Called with a URL when an attribution link is tapped.
  ///
  /// Null leaves the credit as plain text. Opening a URL needs `url_launcher`,
  /// and a map package should not force that dependency on every app just to
  /// render a credit line — so wiring it is one line in yours.
  final ValueChanged<String>? onAttributionTap;

  /// Where the user is, if you want it drawn.
  ///
  /// **This package does not SOURCE location** — Apple's `MLNLocationManager`
  /// is a protocol for the same reason. Your app already has a location plugin,
  /// a permission flow and an accuracy/battery policy; a map package taking a
  /// `geolocator` dependency would duplicate all three badly, on six platforms
  /// with six different permission rules. Feed this from what you already use,
  /// and null hides the puck.
  final MapUserLocation? userLocation;

  /// How the camera follows [userLocation] — Apple `MLNUserTrackingMode`.
  ///
  /// Ignored while [userLocation] is null, and **a user gesture does not cancel
  /// it**: tracking is your state, so you decide when a pan means "stop
  /// following". Watch `controller.onCameraMoveStart` for a gesture reason and
  /// set this back to [MapUserTrackingMode.none] if that is what you want —
  /// making that choice for you is how a map ends up fighting its user.
  final MapUserTrackingMode userTrackingMode;

  /// Replaces the default puck. Gets the current location; return any widget.
  final Widget Function(BuildContext, MapUserLocation)? userLocationBuilder;

  @override
  State<MapLibreMap> createState() => _MapLibreMapState();
}

class _MapLibreMapState extends State<MapLibreMap> {
  // Set only when the widget owns the controller (none was provided).
  MapLibreMapController? _internalController;
  MapLibreMapController get _controller =>
      widget.controller ?? _internalController!;

  Future<void>? _attach;
  StreamSubscription<void>? _styleLoads;

  /// What the current style's sources require be credited.
  ///
  /// Rebuilt from every style load rather than cached at attach: a style load
  /// replaces every source, so the previous document's credits would linger
  /// over a map that no longer uses its tiles — which is worse than showing
  /// none, because it is wrong rather than missing.
  List<MapAttribution> _attributions = const [];

  Timer? _attributionRetry;

  /// Re-reads the credits, retrying briefly because they arrive LATE.
  ///
  /// A source's attribution is usually not in the style document at all — it
  /// comes from the TileJSON the source points at, which mbgl fetches after the
  /// style has loaded. So reading once from `onStyleLoaded` finds nothing, and
  /// the bar renders empty forever over a map that legally requires a credit.
  /// Caught by an integration test against a real tile server; a fake style
  /// with an inline attribution would never have shown it.
  ///
  /// Bounded, and stops at the first non-empty answer: within one style the
  /// credits can appear but not vanish, so there is nothing to keep watching
  /// for afterwards.
  /// The app's markers plus the location puck, if there is one.
  ///
  /// The puck goes LAST so it draws on top of the app's markers — you are
  /// always the most important thing on your own map — and at a high zIndex so
  /// that stays true if the app sets its own.
  List<MapLibreMarker> _markersWithPuck(BuildContext context) {
    final location = widget.userLocation;
    if (location == null) return widget.markers;
    final builder = widget.userLocationBuilder;
    return [
      ...widget.markers,
      MapLibreMarker(
        key: const ValueKey('maplibre.user-location'),
        point: location.position,
        zIndex: 1 << 20,
        child: builder != null
            ? builder(context, location)
            : UserLocationPuck(
                location: location,
                metresPerPixel: _metresPerPixel(location.position.latitude),
              ),
      ),
    ];
  }

  /// The zoom the accuracy halo is sized against.
  ///
  /// Refreshed when the camera SETTLES, not on every tick: `getCamera` is
  /// async, the halo only has to be right once the map stops, and a
  /// setState-per-camera-tick at 120 Hz to resize one circle would be a poor
  /// trade. Seeded from the initial camera so the first frame is not wrong.
  double _zoomForHalo = 0;
  StreamSubscription<Object?>? _moveEnds;

  /// Ground resolution at [latitude] for the current zoom, so the accuracy halo
  /// is drawn at its true size rather than a fixed pixel radius.
  double _metresPerPixel(double latitude) {
    final zoom = _zoomForHalo;
    // Web Mercator: the 512 px tile size mbgl uses, not the 256 px of the
    // original formula — using 256 here draws every halo at double size.
    return 40075016.686 *
        math.cos(latitude * math.pi / 180) /
        (512 * math.pow(2, zoom));
  }

  /// Keeps the camera on the user, per [MapLibreMap.userTrackingMode].
  Future<void> _applyTracking() async {
    final location = widget.userLocation;
    final mode = widget.userTrackingMode;
    if (location == null || mode == MapUserTrackingMode.none) return;
    final bearing = switch (mode) {
      MapUserTrackingMode.followWithHeading => location.heading,
      MapUserTrackingMode.followWithCourse => location.course,
      _ => null,
    };
    // easeTo, not jumpTo: a fix arrives every second or so and jumping makes the
    // map twitch. Short enough not to lag behind the next one.
    await _controller.camera.easeTo(
      CameraOptions(center: location.position, bearing: bearing),
      duration: const Duration(milliseconds: 300),
    );
  }

  void _refreshAttributions() {
    _attributionRetry?.cancel();
    _attributionRetry = null;
    if (!widget.showAttribution) return;
    var attempts = 0;
    void read() {
      if (!mounted) return;
      final next = _controller.style.getAttributions();
      final unchanged =
          next.length == _attributions.length &&
          next.every(_attributions.contains);
      if (!unchanged) setState(() => _attributions = next);
      if (next.isNotEmpty || ++attempts > 40) {
        _attributionRetry?.cancel();
        _attributionRetry = null;
      }
    }

    read();
    if (_attributions.isEmpty) {
      _attributionRetry = Timer.periodic(
        const Duration(milliseconds: 250),
        (_) => read(),
      );
    }
  }

  @override
  void initState() {
    super.initState();
    if (widget.controller == null) {
      _internalController = MapLibreMapController();
    }
    // Subscribe BEFORE attaching: the first style load is the one an app most
    // wants to hear about, and it can complete before attach's future does.
    _styleLoads = _controller.onStyleLoaded.listen((_) {
      if (!mounted) return;
      _refreshAttributions();
      widget.onStyleLoaded?.call();
    });
    _zoomForHalo = widget.options.initialCamera.zoom;
    _moveEnds = _controller.onCameraMoveEnd.listen((_) async {
      if (!mounted || widget.userLocation?.accuracy == null) return;
      final camera = await _controller.camera.getCamera();
      if (!mounted || camera.zoom == _zoomForHalo) return;
      setState(() => _zoomForHalo = camera.zoom);
    });
    _controller.style.retainRuntimeStyle = widget.retainRuntimeStyle;
    // The attach itself is in didChangeDependencies: it needs the view's device
    // pixel ratio, and MediaQuery is not readable from initState.
  }

  bool _attachedOnce = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_attachedOnce) return;
    _attachedOnce = true;
    _attach = _controller.attach(
      styleUri: widget.style,
      options: _resolvedOptions,
    );
    _applyModelsWhenAttached(const <MapLibreModel>[], widget.models);
  }

  /// [MapOptions] with [MapOptions.pixelRatio] filled in from THIS view.
  ///
  /// Resolved from the widget's own `MediaQuery` rather than left to the
  /// platform, which falls back to the implicit view — the primary display's,
  /// which is wrong for a second window or a window opened on a display of a
  /// different scale. The engine consumes the ratio at construction and has no
  /// setter, so getting it right here is the only chance to get it right at
  /// all.
  MapOptions get _resolvedOptions => widget.options.pixelRatio != null
      ? widget.options
      : widget.options.copyWith(
          pixelRatio: MediaQuery.devicePixelRatioOf(context),
        );

  /// Applies a model diff once the native map exists.
  ///
  /// Loading parses the `.glb` synchronously and throws on a bad file, so failures
  /// are reported through [FlutterError] rather than becoming an unhandled async
  /// error or a silently missing model.
  void _applyModelsWhenAttached(
    List<MapLibreModel> previous,
    List<MapLibreModel> next,
  ) {
    _attach?.then((_) {
      if (!mounted) return;
      _syncModels(previous, next);
    });
  }

  void _syncModels(List<MapLibreModel> previous, List<MapLibreModel> next) {
    final before = <String, MapLibreModel>{for (final m in previous) m.id: m};
    final after = <String, MapLibreModel>{for (final m in next) m.id: m};

    for (final id in before.keys) {
      if (!after.containsKey(id)) _controller.removeModel(id);
    }
    for (final model in next) {
      final old = before[model.id];
      try {
        if (old == null || !model.isSamePlacementSourceAs(old)) {
          // New, a different mesh, or a changed spin: has to be (re)loaded.
          _controller.addModel(model);
        } else if (model != old) {
          // Placement only — move it in place. Re-adding would re-parse the
          // whole .glb, which for a real model is tens of megabytes.
          _controller.updateModel(model);
        }
      } on ArgumentError catch (error, stack) {
        FlutterError.reportError(
          FlutterErrorDetails(
            exception: error,
            stack: stack,
            library: 'maplibre_flutter',
            context: ErrorDescription(
              'while loading model "${model.id}" from "${model.assetPath}"',
            ),
          ),
        );
      }
    }
  }

  @override
  void didUpdateWidget(MapLibreMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.userLocation != oldWidget.userLocation ||
        widget.userTrackingMode != oldWidget.userTrackingMode) {
      unawaited(_applyTracking());
    }
    if (widget.controller != oldWidget.controller) {
      // The controller was swapped. Release the old binding (dispose if we
      // owned it, else just detach the native map), then attach the new one.
      if (oldWidget.controller == null) {
        _internalController?.dispose();
        _internalController = null;
      } else {
        oldWidget.controller!.detach();
      }
      if (widget.controller == null) {
        _internalController = MapLibreMapController();
      }
      // Only now is `_controller` safe to read: swapping a provided controller
      // for none leaves BOTH null until the line above runs.
      _controller.style.retainRuntimeStyle = widget.retainRuntimeStyle;
      setState(() {
        _attach = _controller.attach(
          styleUri: widget.style,
          options: _resolvedOptions,
        );
      });
    } else {
      // Sync the flag BEFORE the style push: flipping retainRuntimeStyle on in
      // the same rebuild that changes the style should retain, not miss by one.
      _controller.style.retainRuntimeStyle = widget.retainRuntimeStyle;
      if (widget.style != oldWidget.style) {
        // Declarative style: push the new style to the native map.
        _controller.setStyle(widget.style);
      }
    }
    if (!identical(widget.models, oldWidget.models)) {
      // A style change drops custom layers, but the core re-adds retained models
      // itself, so this only has to handle what the caller actually changed.
      _applyModelsWhenAttached(oldWidget.models, widget.models);
    }
  }

  @override
  void dispose() {
    _attributionRetry?.cancel();
    _attributionRetry = null;
    _moveEnds?.cancel();
    _moveEnds = null;
    _styleLoads?.cancel();
    _styleLoads = null;
    // Dispose the controller only if we created it; otherwise just tear down the
    // native map and leave the owner's controller object intact.
    if (widget.controller == null) {
      _internalController?.dispose();
    } else {
      widget.controller!.detach();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<void>(
      future: _attach,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done ||
            _controller.renderHandle == null) {
          return const SizedBox.shrink();
        }
        final embed = _MapEmbed(
          controller: _controller,
          markers: _markersWithPuck(context),
          onTap: widget.onTap,
          gestures: widget.effectiveGestures,
        );
        if (!widget.showAttribution) return embed;
        // ABOVE the marker overlay: a credit hidden behind a cluster of pins is
        // not displayed, and "displayed" is the licence condition.
        return Stack(
          fit: StackFit.expand,
          children: [
            embed,
            MapLibreAttributionBar(
              attributions: _attributions,
              onLinkTap: widget.onAttributionTap,
              alignment: widget.attributionAlignment,
            ),
          ],
        );
      },
    );
  }
}

/// Resolves the render split (CLAUDE.md §3) to a concrete embed widget. This is
/// the only place that branches on [MapLibreRenderHandle].
class _MapEmbed extends StatelessWidget {
  const _MapEmbed({
    required this.controller,
    this.markers = const <MapLibreMarker>[],
    this.onTap,
    this.gestures = const MapGestureSettings(),
  });

  final MapLibreMapController controller;
  final List<MapLibreMarker> markers;
  final ValueChanged<MapTapEvent>? onTap;
  final MapGestureSettings gestures;

  @override
  Widget build(BuildContext context) {
    final handle = controller.renderHandle!;
    final projector = controller.projector;

    // A MARKER IS PART OF THE MAP, not a panel over it.
    //
    // Every map behaves this way: tapping a pin selects it, dragging FROM a pin
    // pans the map underneath. Both fall out of Flutter's gesture arena — a tap
    // is won by the marker's recogniser, a drag by the map's — but only if both
    // are in the hit path, and that means the gesture layer has to be an
    // ANCESTOR of the markers rather than a sibling beneath them.
    //
    // Stacking the overlay on top instead put an opaque pin between the pointer
    // and the gesture layer, so a drag or a wheel starting on a pin reached
    // nothing at all. Pins cover the interesting parts of a map, so that made
    // the map unusable exactly where the user was looking.
    //
    // This is the complement of the app-overlay rule, not an exception to it: a
    // Card the app stacks over the map is OUTSIDE the gesture layer and must
    // keep blocking (gestures_over_overlay_test.dart). What decides is which
    // side of the gesture layer a widget is on — which is a structural
    // question, not a hit-test-behaviour one.
    final overlay = (projector == null || markers.isEmpty)
        ? null
        : MarkerOverlay(projector: projector, markers: markers);

    Widget map;
    switch (handle) {
      case TextureHandle(:final textureId):
        map = _TextureMapView(
          controller: controller,
          textureId: textureId,
          gestures: gestures,
          // Handed DOWN rather than stacked on top, so the gesture layer ends
          // up an ANCESTOR of the markers. See the overlay's own comment there.
          overlay: overlay,
        );
      case PlatformViewHandle():
        map = _PlatformView(handle: handle);
      case ElementViewHandle(:final viewType):
        // Web tier (BOTH web packages): the map is the host DOM element
        // registered under [viewType] by the web controller's view factory. It
        // receives pointer/scroll/gesture events natively — no Dart gesture
        // layer (web mirrors the mobile tier, CLAUDE.md §3).
        //
        // So overlays here need `PointerInterceptor`, and an opaque hit test
        // will NOT do what it does on the other tiers: the leak is not Flutter
        // arbitration but the DOM, and a Flutter widget painted over a platform
        // view puts nothing in front of it as far as the browser is concerned.
        // `PointerInterceptor` inserts the blocking element the browser needs.
        // This is the app's call — the map cannot wrap widgets it does not own.
        map = HtmlElementView(viewType: viewType);
    }

    // Anchored widgets need a projector. Absent one (a tier that can't project),
    // there is no overlay and no map-tap — graceful degradation (CLAUDE.md §3).
    if (projector == null) return map;

    // Map taps: a tap on a marker is consumed by the marker (it is hit-tested
    // first, being in front); a tap on empty space falls through the
    // (transparent) overlay to this detector and reports a LatLng.
    if (onTap case final onTap?) {
      map = _MapTapDetector(
        // A tap that turns out to be the first of a double tap must NOT be
        // reported: it is the zoom gesture starting, and reporting it drops a
        // pin (or opens a sheet) every time the user zooms. Apple and Android
        // both suppress it — `requireGestureRecognizerToFail:` and
        // `onSingleTapConfirmed` — and only gl-js reports both, because that is
        // what a browser does with click and dblclick.
        awaitDoubleTap: gestures.interactive && gestures.doubleTapZoomEnabled,
        onTap: (position) {
          final point = projector.unproject(position);
          if (point != null) {
            onTap(MapTapEvent(point: point, screenPoint: position));
          }
        },
        child: map,
      );
    }

    // Only the tiers that could not take it below: a platform/element view owns
    // its own gestures, so there is no Dart gesture layer to be inside of.
    if (overlay == null || handle is TextureHandle) return map;
    return Stack(
      fit: StackFit.expand,
      children: [
        map,
        Positioned.fill(child: overlay),
      ],
    );
  }
}

/// Reports map taps, holding each one back until a double tap has been ruled
/// out.
///
/// A `GestureDetector` rather than the raw `Listener` the zoom uses, and that is
/// the point: the arena is what stops a tap consumed by a MARKER from also
/// being reported as a map tap. A Listener sees every pointer in the hit path
/// whether or not anything else claimed it, so tapping a pin would drop a pin
/// under it.
///
/// The cost is real and is the same one Apple and Android pay: with
/// [awaitDoubleTap] a single tap is reported ~300 ms late, because that is how
/// long it takes to know it was single. Turning off
/// `MapGestureSettings.doubleTapZoomEnabled` removes both the gesture and the
/// latency.
class _MapTapDetector extends StatefulWidget {
  const _MapTapDetector({
    required this.onTap,
    required this.awaitDoubleTap,
    required this.child,
  });

  final ValueChanged<Offset> onTap;
  final bool awaitDoubleTap;
  final Widget child;

  @override
  State<_MapTapDetector> createState() => _MapTapDetectorState();
}

class _MapTapDetectorState extends State<_MapTapDetector> {
  Timer? _pending;
  Offset? _pendingAt;
  Offset? _lastTapPos;
  int _lastTapUs = 0;
  final Stopwatch _clock = Stopwatch()..start();

  @override
  void dispose() {
    _pending?.cancel();
    super.dispose();
  }

  /// Reports the held tap now. Called when something proves it was single.
  void _flush() {
    _pending?.cancel();
    _pending = null;
    if (_pendingAt case final at?) {
      _pendingAt = null;
      widget.onTap(at);
    }
  }

  void _drop() {
    _pending?.cancel();
    _pending = null;
    _pendingAt = null;
  }

  void _onTapUp(TapUpDetails details) {
    final at = details.localPosition;
    if (!widget.awaitDoubleTap) {
      widget.onTap(at);
      return;
    }
    final nowUs = _clock.elapsedMicroseconds;
    final previous = _lastTapPos;
    if (previous != null &&
        nowUs - _lastTapUs <= _kDoubleTapWindowUs &&
        (at - previous).distance <= _kTapSlop) {
      // The second of a pair: drop this one AND the one still held.
      _drop();
      _lastTapPos = null;
      return;
    }
    // A tap that is NOT the pair of the held one proves that one was single —
    // report it now rather than making the user wait out a window its own
    // successor has already closed. Cancelling it instead loses it outright,
    // which is what tapping twice in two different places used to do.
    _flush();
    _lastTapPos = at;
    _lastTapUs = nowUs;
    _pendingAt = at;
    _pending = Timer(const Duration(microseconds: _kDoubleTapWindowUs), _flush);
  }

  @override
  Widget build(BuildContext context) =>
      GestureDetector(onTapUp: _onTapUp, child: widget.child);
}

/// Desktop tier: embeds the rendered map [Texture]. Reports the view's size +
/// DPR so the core renders at the right resolution and aspect ratio (and follows
/// window resizes), and drives pan/zoom from Flutter gestures when the controller
/// supports it (CLAUDE.md §3: the desktop tier handles gestures in Dart).
///
/// On tiers whose texture *lags* the widget box during a resize
/// ([MapLibreMapController.debounceResize] — the Windows CPU-readback present), it
/// also **masks** the resize: while the window is actively being dragged it holds
/// the core at one size and cover-fits that frozen frame to the moving box (a
/// small uniform crop, not a stretch), pushing the real resize once the drag
/// settles. The widget decides when to resize and commits the new size
/// ([_committedSize]) once the controller's `resize` completes, which on the
/// masked tier is when a frame at that size has been published.
class _TextureMapView extends StatefulWidget {
  const _TextureMapView({
    required this.controller,
    required this.textureId,
    this.gestures = const MapGestureSettings(),
    this.overlay,
  });

  final MapLibreMapController controller;
  final int textureId;
  final MapGestureSettings gestures;

  /// The marker overlay, composited INSIDE the gesture layer.
  ///
  /// It is a parameter rather than something stacked over this widget so that
  /// the gesture layer is an ancestor of the markers: that is what puts the
  /// map's recognisers and a marker's own in the same arena, which is what
  /// makes tap-selects-pin and drag-pans-map both work.
  final Widget? overlay;

  @override
  State<_TextureMapView> createState() => _TextureMapViewState();
}

class _TextureMapViewState extends State<_TextureMapView> {
  // Masked tiers only: the size the core is currently rendering — i.e. the size
  // of the frame the texture is showing. We cover-fit this frozen frame to the
  // (possibly different) box while a drag is in flight. Null until the first
  // layout / on non-masked tiers (which resize live and render the bare texture).
  Size? _committedSize;
  // The latest size asked of the core, so an older resize finishing late
  // doesn't commit its size over a newer one.
  Size? _requestedSize;
  Timer? _resizeDebounce;
  // Masked tiers, during a resize: a snapshot of the last frame at
  // [_committedSize], shown cover-fitted in place of the live texture. The
  // texture can't be trusted then: the plugin pulls each new frame on the
  // raster thread, so the first frame at the new size reached it a frame or two
  // before Dart could commit that size, and was stretched into the old box. An
  // image of known size can't be. Dropped together with the commit.
  ui.Image? _mask;
  bool _masking = false;

  @override
  void dispose() {
    _resizeDebounce?.cancel();
    _mask?.dispose();
    super.dispose();
  }

  Future<void> _captureMask() async {
    final image = await widget.controller.snapshotImage();
    if (!mounted || !_masking) {
      image?.dispose();
      return;
    }
    setState(() => _mask = image);
  }

  // Drive the core's resize during layout (before paint), the desktop-core analog
  // of the web tier's ResizeObserver-driven resize. On masked tiers, debounce it
  // during an active drag so the produced frame stays frozen at [_committedSize]
  // (giving the cover-fit below a stable, known size to mask with) and apply the
  // first sizing immediately so the map fills the window on load. Other tiers
  // resize live every layout — their present catches up within ~a frame.
  void _syncSize(Size size, double dpr) {
    if (!size.isFinite || size.isEmpty) return;
    if (!widget.controller.debounceResize) {
      widget.controller.resize(size);
      return;
    }
    if (_committedSize == null) {
      _committedSize = size; // first sizing: apply immediately
      widget.controller.resize(size);
      return;
    }
    if (size == _committedSize) return;
    _requestedSize = size;
    if (!_masking) {
      // The core is still at [_committedSize] (the resize goes out after the
      // debounce), so this captures the old frame.
      _masking = true;
      unawaited(_captureMask());
    }
    _resizeDebounce?.cancel();
    _resizeDebounce = Timer(const Duration(milliseconds: 100), () async {
      if (!mounted) return;
      // The new size is committed once the controller reports a frame at it,
      // not when it is asked for: until then the texture still holds the old
      // frame, and fitting that into the new size squashed it for a moment.
      await widget.controller.resize(size);
      if (!mounted || _requestedSize != size) return;
      final mask = _mask;
      setState(() {
        _committedSize = size;
        _masking = false;
        _mask = null;
      });
      // After the frame that stops drawing it.
      WidgetsBinding.instance.addPostFrameCallback((_) => mask?.dispose());
    });
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        final dpr = MediaQuery.devicePixelRatioOf(context);
        _syncSize(size, dpr);

        // During a masked resize, the snapshot of the frame at [_committedSize]
        // stands in for the texture (see [_mask]); the fit below treats both
        // alike.
        final mask = _mask;
        Widget map = mask != null
            ? RawImage(image: mask, fit: BoxFit.fill)
            : Texture(textureId: widget.textureId);

        // Mask the resize stretch on lagging tiers: cover-fit the frozen frame
        // (rendered at [_committedSize]) to the current box UNIFORMLY, so it crops
        // slightly instead of stretching. In steady state _committedSize == box,
        // so cover is an exact uniform scale (no crop) — identical to the bare
        // texture. Gestures wrap OUTSIDE this fit stack so pointer coordinates stay
        // in widget-box (logical) space.
        final committed = _committedSize;
        if (committed != null && size.isFinite && !size.isEmpty) {
          map = SizedBox.fromSize(
            size: size,
            child: ClipRect(
              child: FittedBox(
                fit: BoxFit.cover,
                clipBehavior: Clip.hardEdge,
                child: SizedBox.fromSize(size: committed, child: map),
              ),
            ),
          );
        }

        // `interactive: false` skips the layer entirely rather than gating each
        // gesture inside it: that also skips the GLOBAL pointer route the
        // gesture state installs, so a non-interactive map costs nothing per
        // pointer event anywhere on screen. Taps are unaffected — they are
        // wired in _MapEmbed, above this.
        // Inside the gesture wrapper below, and above the texture.
        if (widget.overlay case final overlay?) {
          map = Stack(
            fit: StackFit.expand,
            children: [
              map,
              Positioned.fill(child: overlay),
            ],
          );
        }

        final handler = widget.controller.gestureHandler;
        if (widget.gestures.interactive && handler != null) {
          map = _DesktopMapGestures(
            handler: handler,
            onDoubleTapZoom: widget.controller.zoomInAbout,
            onCameraMove: widget.controller.reportCameraMove,
            motionStops: widget.controller.gestureMotionStops,
            // Null on a tier without the capability, which simply means no
            // rotate or tilt — pan and zoom are unaffected.
            rotator: widget.controller.rotateHandler,
            gestures: widget.gestures,
            child: map,
          );
        }
        return map;
      },
    );
  }
}

/// Embeds a native view. The mobile tier reaches here: Android composites the
/// map's `SurfaceView` via Hybrid Composition, iOS embeds `MLNMapView` via
/// `UiKitView`. The concrete view factory is registered by each platform
/// package.
class _PlatformView extends StatelessWidget {
  const _PlatformView({required this.handle});

  final PlatformViewHandle handle;

  @override
  Widget build(BuildContext context) {
    switch (defaultTargetPlatform) {
      case TargetPlatform.android:
        return _AndroidView(handle: handle);
      case TargetPlatform.iOS:
        return UiKitView(
          viewType: handle.viewType,
          creationParams: handle.creationParams,
          creationParamsCodec: const StandardMessageCodec(),
        );
      default:
        return _UnimplementedEmbed(
          label: 'platform view "${handle.viewType}" on $defaultTargetPlatform',
        );
    }
  }
}

/// Android embed via **Hybrid Composition** (`PlatformViewLink` +
/// `PlatformViewsService.initSurfaceAndroidView`), so the map's `SurfaceView`
/// composites directly in the view hierarchy with correct gestures and
/// accessibility — unlike the plain `AndroidView` (texture-layer) path, which
/// shunts SurfaceViews into a virtual display. On capable devices (Flutter
/// 3.44+, Android API 34+, Vulkan) this is transparently upgraded to Hybrid
/// Composition Plus (HCPP) when the app manifest sets
/// `io.flutter.embedding.android.EnableHcpp`; otherwise it falls back to
/// classic Hybrid Composition.
class _AndroidView extends StatelessWidget {
  const _AndroidView({required this.handle});

  final PlatformViewHandle handle;

  @override
  Widget build(BuildContext context) {
    return PlatformViewLink(
      viewType: handle.viewType,
      surfaceFactory: (context, controller) {
        return AndroidViewSurface(
          controller: controller as AndroidViewController,
          hitTestBehavior: PlatformViewHitTestBehavior.opaque,
          gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
        );
      },
      onCreatePlatformView: (params) {
        return PlatformViewsService.initSurfaceAndroidView(
            id: params.id,
            viewType: handle.viewType,
            layoutDirection: TextDirection.ltr,
            creationParams: handle.creationParams,
            creationParamsCodec: const StandardMessageCodec(),
            onFocus: () => params.onFocusChanged(true),
          )
          ..addOnPlatformViewCreatedListener(params.onPlatformViewCreated)
          ..create();
      },
    );
  }
}

class _UnimplementedEmbed extends StatelessWidget {
  const _UnimplementedEmbed({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    assert(() {
      debugPrint('MapLibreMap: embedding for $label not wired yet.');
      return true;
    }());
    return const SizedBox.shrink();
  }
}

/// Translates pointer gestures over a desktop map `Texture` into relative camera
/// moves on a [MapLibreGestureHandler]: drag (or trackpad) pans, pinch or the
/// scroll wheel zooms about the pointer. The desktop tier handles gestures in
/// Dart so every desktop platform shares this behaviour (CLAUDE.md §3).
/// What a single gesture has committed to doing.
///
/// Latched on the first threshold crossing and held until the gesture ends, so
/// the recognizers cannot bleed into one another.
/// `none` doubles as "pan/zoom", which is the default behaviour: it is NOT
/// latched, so rotate and shove stay able to take over the moment they cross
/// their thresholds. Latching a pan mode on the first update — when rotation is
/// necessarily still ~0 — makes rotation permanently unreachable.
enum _GestureMode { none, rotate, shove }

/// What counts as a double tap. Shared by the zoom recogniser and by the map's
/// tap detector, which has to suppress the taps a double tap is made of — if
/// the two disagreed, a tap would be swallowed with no zoom to show for it, or
/// a zoom would arrive with a spurious tap beside it.
const int _kDoubleTapWindowUs = 300000; // Flutter's kDoubleTapTimeout
const double _kTapSlop = 18; // kDoubleTapTouchSlop

class _DesktopMapGestures extends StatefulWidget {
  const _DesktopMapGestures({
    required this.handler,
    required this.child,
    this.rotator,
    this.gestures = const MapGestureSettings(),
    this.onDoubleTapZoom,
    this.onCameraMove,
    this.motionStops,
  });

  final MapLibreGestureHandler handler;
  final MapLibreRotateHandler? rotator;
  final MapGestureSettings gestures;

  /// Zooms in one level about a point, animated. Null on a tier without the
  /// camera-command capability, which simply means no double-tap zoom.
  ///
  /// Deliberately a callback rather than the capability itself: the anchored
  /// ease belongs to the camera, and this layer knowing how to drive one would
  /// put camera policy in the gesture recogniser.
  final Future<void> Function(Offset anchor)? onDoubleTapZoom;

  /// Reports the start and end of a user-driven camera change, and WHY.
  ///
  /// This layer is the only thing in the stack that knows a pan from a pinch
  /// from a twist from a shove: mbgl's own `CameraChangeMode` is just
  /// `{Immediate, Animated}`, so every SDK synthesises the richer reason in its
  /// platform layer. Ours is in Dart, which is a structural advantage worth
  /// banking rather than an accident.
  final void Function(
    Set<MapCameraChangeReason> reasons, {
    required bool ended,
  })?
  onCameraMove;

  /// Fires when app code moves the camera, which stops a pan's fling — gl-js
  /// `stop()` ends its handlers' inertia and Apple's `cancelTransitions` its
  /// deceleration. A finger still on the map is left alone.
  final Listenable? motionStops;

  final Widget child;

  @override
  State<_DesktopMapGestures> createState() => _DesktopMapGesturesState();
}

class _DesktopMapGesturesState extends State<_DesktopMapGestures>
    with SingleTickerProviderStateMixin {
  Offset _lastFocalPoint = Offset.zero;
  double _lastScale = 1;

  // Which interaction this gesture has committed to, latched on the first
  // threshold crossing and held until the gesture ends.
  //
  // Without a latch the recognizers bleed into each other: a twist drags the
  // map with it, and a shove both zooms and turns. The MapLibre Android SDK
  // does the same — its shove is mutually exclusive with scale AND rotate, and
  // it disables the move gesture outright while shoving
  // (MapGestureDetector.java).
  _GestureMode _mode = _GestureMode.none;

  /// The reasons reported for the gesture in progress, or null between them.
  ///
  /// Accumulated rather than decided up front, because one gesture legitimately
  /// carries several: a twisting pinch is `{gesturePinch, gestureRotate}`, which
  /// is exactly why the payload is a Set and not a single value.
  Set<MapCameraChangeReason>? _liveReasons;

  /// Starts (or widens) the reported reason set for the gesture in progress.
  void _reportReason(MapCameraChangeReason reason) {
    final live = _liveReasons;
    if (live == null) {
      _liveReasons = {reason};
      widget.onCameraMove?.call({reason}, ended: false);
      return;
    }
    if (live.add(reason)) {
      // A gesture that grows a second reason mid-flight — a pinch that starts
      // twisting — re-reports rather than staying silent, so a listener
      // filtering on `isRotation` is not stuck with the first classification.
      widget.onCameraMove?.call(Set.of(live), ended: false);
    }
  }

  /// Ends the reported gesture, if one was reported.
  void _endReasons() {
    _inertiaHoldsReasons = false;
    final live = _liveReasons;
    _liveReasons = null;
    if (live != null) widget.onCameraMove?.call(live, ended: true);
  }

  /// Whether a fling is carrying the released pan's reasons. The fling is the
  /// same pan, carried on: the camera is still moving because of the user, so
  /// `movingBecause` keeps saying so until the glide stops. Ending the reasons
  /// on release instead — as this layer once did — told every listener the
  /// gesture was over while the map was visibly still moving; a second map
  /// following this one's gestures stopped dead and the two came apart.
  bool _inertiaHoldsReasons = false;

  @override
  void didUpdateWidget(_DesktopMapGestures old) {
    super.didUpdateWidget(old);
    if (!identical(old.motionStops, widget.motionStops)) {
      old.motionStops?.removeListener(_stopInertia);
      widget.motionStops?.addListener(_stopInertia);
    }
  }

  // ScaleUpdateDetails.rotation is CUMULATIVE radians since the gesture began,
  // not a per-frame delta — applying it directly would spin the map by an
  // ever-growing amount every frame.
  //
  // Worse, it arrives WRAPPED. Flutter derives it from atan2 differences, so a
  // geometric 4.6-degree twist can be reported as -6.203 rad — the same angle
  // the other way round. Comparing that raw value against a deadzone means the
  // deadzone is exceeded on the very first update of any two-finger gesture, so
  // a pinch would immediately latch to rotate; measured, not assumed, from an
  // instrumented run. Hence: unwrap each frame's delta into (-pi, pi] and keep
  // our own running total to threshold against.
  double _lastRawRotation = 0;
  double _rotationAccum = 0;
  Offset _rotateAnchor = Offset.zero;

  /// Wraps [radians] into (-pi, pi].
  static double _normalizeAngle(double radians) {
    const twoPi = 2 * math.pi;
    var x = radians % twoPi;
    if (x > math.pi) x -= twoPi;
    if (x <= -math.pi) x += twoPi;
    return x;
  }

  // Where each pointer was when the shove detector last sampled, so the
  // per-finger dy can be measured. ScaleUpdateDetails carries only a focal
  // point, a scale and a rotation — no per-pointer positions — which is why a
  // shove cannot be recognised from it at all (see [_maybeShove]).
  final Map<int, Offset> _shoveOrigin = <int, Offset>{};

  // Secondary-button / ctrl drag: the mouse path to rotate and tilt, since a
  // mouse can neither twist nor shove. Without it, rotation is unreachable on
  // Windows, Linux and macOS-with-a-mouse.
  int? _dragRotatePointer;
  Offset _dragRotateLast = Offset.zero;

  // Anchor a pinch zooms about. Tracks the focal point while the gesture is only
  // panning, then FREEZES at pinch onset and stays put for the rest of the zoom.
  // Rationale: a trackpad pinch on Windows/Linux arrives as a two-finger scale
  // gesture whose focal *centroid drifts* as the fingers spread (macOS instead
  // reports the stable cursor). Zooming about the live, drifting centroid — and
  // panning by its delta — slid the map away from the cursor. A frozen anchor
  // makes pinch zoom about a stable point (≈ the cursor) on every desktop tier;
  // it's a no-op on macOS, where the focal doesn't drift.
  Offset _zoomAnchor = Offset.zero;

  // Pan inertia ("fling"): on release with velocity, ease the camera by a glide
  // offset over a computed duration, so the custom rendering engines (desktop core
  // + core-on-mobile) feel like the native SDKs / gl-js. The model is ported from
  // the MapLibre Native Android SDK (MapGestureDetector.onFling): both the glide
  // offset and the animation duration scale with the release speed, so the fling
  // correlates with how hard you flicked — bounded by a speed cap + a max distance.
  Ticker? _inertiaTicker;
  Offset _flingOffset = Offset.zero; // total glide for this fling (logical px)
  double _flingDurationMs = 0;
  Offset _flingApplied = Offset.zero; // glide applied so far (logical px)

  // Only fling if released faster than this (ignore slow/precise drags).
  static const double _inertiaStartSpeed = 120; // logical px/s
  // Cap the release speed. The Android SDK leans on the OS max-fling velocity; we
  // cap explicitly so a velocity spike can't produce a runaway glide.
  static const double _inertiaMaxSpeed = 5000; // logical px/s
  // SDK fling formula (MapGestureDetector.onFling):
  //   animationTime(ms) = speed / (7 / tiltFactor) + base
  // tiltFactor is 1.5 in the 2D (no-tilt) case → divisor 10.5; base is the SDK's
  // ANIMATION_DURATION_FLING_BASE. Clamp very fast flicks to a max duration.
  static const double _flingTimeDivisor = 10.5;
  static const double _flingBaseTimeMs = 150;
  static const double _flingMaxTimeMs = 1000;
  // SDK glide factor (their 0.28): offset = velocity * animationTime * factor,
  // tuned so the glide begins ≈ at the pre-release pan speed.
  static const double _flingOffsetFactor = 0.28;
  // Hard cap on glide distance — "a max distance the map can move even for a very
  // fast flick" (the Google-Maps-like bound the velocity cap also enforces).
  static const double _flingMaxDistance = 1000; // logical px
  // Floor for a velocity sample's dt. High-refresh (120Hz ProMotion) and coalesced
  // touch events can fire sub-millisecond apart; a tiny dt makes the instantaneous
  // pdx/dt explode into a bogus multi-thousand-px/s spike that the EMA latches onto
  // (the "a small flick spins the world 10-20× at zoom 0" bug). One ~120Hz frame.
  static const double _minVelocitySampleDt = 1 / 120; // ≈ 0.0083 s

  // We track the drag velocity ourselves (EMA of focal deltas over time) rather
  // than trusting ScaleEndDetails.velocity, which is unreliable / often ~zero for
  // single-pointer drags — that was why the fling never fired on the desktop/core
  // tier. Mirrors the web-core C++ velocity tracking.
  final Stopwatch _clock = Stopwatch()..start();
  Offset _dragVelocity = Offset.zero; // logical px/s
  int _lastMoveUs = 0;
  // True once a gesture has zoomed (pinch / scale change). Such a gesture must not
  // fling a pan on release — the focal drift of a zoom isn't a pan flick.
  bool _gestureHadScale = false;

  // True while a trackpad two-finger pan-zoom gesture is active (set from the raw
  // PointerPanZoom events). Used to scope the Linux trackpad pan gain to that path
  // only — never a mouse click-drag (single pointer) or the scroll-wheel path.
  bool _inTrackpadPanZoom = false;

  // The live pointer (cursor) position, tracked from hover/move/down. Used as the
  // pinch zoom anchor: a trackpad pinch's gesture focal carries GTK's bogus initial
  // pan offset (~tens of px), so it doesn't sit on the cursor — the real pointer
  // position does. On macOS the cursor == focal, so this is equivalent there.
  Offset _lastPointerPos = Offset.zero;
  // The pointer position one hover ago. On Linux, GTK warps the pointer to the
  // two-finger centroid when a trackpad gesture begins, firing one spurious
  // large-delta hover just before PointerPanZoomStart; that would anchor the pinch
  // off the cursor. We keep the prior position so the gesture start can undo it.
  Offset _prevPointerPos = Offset.zero;

  // Every pointer currently down, by id. Two things need it:
  //
  //  1. Telling a TOUCH pinch (two real pointers) from a TRACKPAD pinch (zero
  //     pointers down — the gesture arrives as PointerPanZoom). Only the latter
  //     may anchor on the cursor; see [_anchorOnCursor].
  //  2. Recognising a two-finger vertical "shove" for tilt, which
  //     `ScaleUpdateDetails` cannot express — it carries a focal point, a scale
  //     and a rotation, but no per-pointer positions, and a shove is otherwise
  //     indistinguishable from a two-finger pan.
  final Map<int, Offset> _pointers = <int, Offset>{};

  // Whether the pinch may zoom about the live cursor rather than the frozen
  // focal anchor.
  //
  // The cursor override exists for ONE case: a trackpad pinch's gesture focal
  // carries GTK's bogus initial pan offset, so it sits ~tens of px off the
  // cursor while the cursor itself is on the right point (see [_lastPointerPos]).
  // It must NOT apply to a real touch pinch: there is no cursor on a touchscreen,
  // only `PointerMoveEvent`s from both fingers, so [_lastPointerPos] becomes
  // "whichever finger moved last" and the anchor alternates between the two on
  // every frame — the map then chases the fingers instead of zooming about a
  // stable point.
  //
  // Both halves of the condition are deliberate, because they disagree exactly
  // where it matters. `_inTrackpadPanZoom` alone would silently drop back to the
  // frozen focal — reverting the Linux fix — under an embedder that synthesises
  // the scale gesture without emitting `PointerPanZoomStart`. A pointer-count
  // test alone would keep the cursor anchor for a mouse click-drag that left a
  // pointer down. Either regression is invisible on macOS, where the cursor and
  // the focal are the same point.
  bool get _anchorOnCursor => _inTrackpadPanZoom || _pointers.length <= 1;

  // Global-route fallback state. A trackpad pinch / two-finger pan / scroll fires at
  // the cursor position; if an overlay widget (e.g. app controls) sits on top of the
  // map there, the event hit-tests to the overlay and the map's own gesture layer
  // never sees it — so after tapping an overlay button the next pinch does nothing
  // until you click the map. Native and web maps don't let controls block zoom, so
  // we add a global pointer route: when a pan-zoom/scroll lands within the map's
  // bounds but the map's render box is NOT in the hit path (an overlay blocked it),
  // we drive the map from here. When the map IS hit, the normal Listener/Gesture
  // path handles it and the global route stays out (so there is no double-handling).
  bool _blockedPanZoom = false;
  double _blockedLastScale = 1;
  double _blockedLastRotation = 0;
  double _blockedRotationAccum = 0;
  Offset _blockedAnchor = Offset.zero;
  // The true cursor position (global coords), tracked from every hover/move via the
  // global route. Linux's GTK embedder can report a STALE position on trackpad
  // pan-zoom/scroll events (the last click location) — after tapping an overlay
  // control the pinch still reports the control's position even after the cursor has
  // moved onto the map. So for routing/anchoring we trust this, not event.position.
  Offset? _globalCursorPos;

  @override
  void initState() {
    super.initState();
    GestureBinding.instance.pointerRouter.addGlobalRoute(_globalPointerRoute);
    widget.motionStops?.addListener(_stopInertia);
  }

  // Linux's GTK embedder reports touchpad two-finger pan deltas ~2x larger than the
  // equivalent pointer motion (verified from the raw PointerPanZoom stream: the
  // focal delta we apply equals GTK's panDelta, which is itself doubled), so the
  // map slid twice as fast as the fingers — "not natural like other platforms".
  // Scale the pan back on the Linux trackpad pan path only. macOS routes two-finger
  // swipes through scroll (zoom), not this path, and a mouse drag is a single
  // pointer — both already track 1:1 and must stay so.
  static const double _kLinuxTrackpadPanGain = 0.25;

  // Twist must exceed this before it latches. The MapLibre Android SDK uses 3
  // degrees, but backs it with a speed-adaptive second gate we are not porting;
  // at 3 degrees alone an ordinary pinch visibly jitters the bearing, so this is
  // deliberately coarser.
  static const double _kRotateDeadzoneDegrees = 8;

  // Degrees of tilt per logical pixel of two-finger vertical travel. The SDK's
  // SHOVE_PIXEL_CHANGE_FACTOR.
  static const double _kShoveDegreesPerPixel = 0.1;

  // A shove is two fingers moving vertically TOGETHER. Each must travel at
  // least this far, in the same direction, staying near-vertical, while the
  // scale and rotation stay inside their own deadzones.
  static const double _kShoveMinTravel = 12;
  static const double _kShoveMaxHorizontalRatio =
      0.36; // ~20 degrees off vertical

  // Mouse drag-rotate sensitivity. Starting points for the native-feel A/B
  // against the SDKs; horizontal drives bearing, vertical drives pitch, as in
  // maplibre-gl-js's DragRotateHandler.
  static const double _kDragRotateDegreesPerPixel = 0.8;
  static const double _kDragPitchDegreesPerPixel = 0.5;

  double get _panGain =>
      (_inTrackpadPanZoom && defaultTargetPlatform == TargetPlatform.linux)
      ? _kLinuxTrackpadPanGain
      : 1.0;

  /// Stops a fling, and ends the reasons it was carrying.
  void _stopInertia() {
    _inertiaTicker?.stop();
    if (_inertiaHoldsReasons) _endReasons();
  }

  void _onScaleStart(ScaleStartDetails details) {
    _stopInertia(); // a new gesture cancels any ongoing fling
    _lastFocalPoint = details.localFocalPoint;
    _lastScale = 1;
    _dragVelocity = Offset.zero;
    _lastMoveUs = _clock.elapsedMicroseconds;
    _gestureHadScale = false;
    _zoomAnchor = details.localFocalPoint;
    _mode = _GestureMode.none;
    _lastRawRotation = 0;
    _rotationAccum = 0;
    _rotateAnchor = Offset.zero;
    _shoveOrigin.clear();
  }

  /// True when this gesture is a two-finger vertical shove (tilt).
  ///
  /// Detected from raw pointer positions, NOT from the focal delta: a shove and
  /// a two-finger PAN are both "focal moves vertically with scale ~1 and
  /// rotation ~0", so approximating it from `focalDelta.dy` would silently
  /// break panning, which works today. What separates them is that in a shove
  /// both fingers move the same way while their separation holds — which
  /// `ScaleUpdateDetails` cannot express, since it carries no per-pointer
  /// positions.
  bool _isShove(ScaleUpdateDetails details) {
    if (_pointers.length != 2) {
      _shoveOrigin.clear();
      return false;
    }
    // Seed on the first update that actually has two pointers. _onScaleStart
    // fires when the recognizer wins the arena, which is typically while only
    // one pointer is down — seeding there leaves a single entry and the shove
    // can never be recognised.
    if (_shoveOrigin.length != 2 ||
        !_pointers.keys.every(_shoveOrigin.containsKey)) {
      _shoveOrigin
        ..clear()
        ..addAll(_pointers);
      return false; // no travel measured yet
    }
    if ((details.scale - 1.0).abs() > 0.02) return false;
    // The UNWRAPPED total, exactly as the rotate latch below uses. Comparing
    // `details.rotation` here read the raw wrapped value, which Flutter derives
    // from atan2 differences — so a shove whose fingers are not perfectly
    // parallel (i.e. every real one) reported a large rotation on its first
    // update, tripped this deadzone and was never recognised as a shove.
    if (_rotationAccum.abs() > _kRotateDeadzoneDegrees * math.pi / 180) {
      return false;
    }
    final ids = _pointers.keys.toList();
    final a = _pointers[ids[0]]! - (_shoveOrigin[ids[0]] ?? Offset.zero);
    final b = _pointers[ids[1]]! - (_shoveOrigin[ids[1]] ?? Offset.zero);
    if (a.dy.sign != b.dy.sign) return false; // must move together
    if (a.dy.abs() < _kShoveMinTravel || b.dy.abs() < _kShoveMinTravel) {
      return false;
    }
    // Near-vertical: a diagonal two-finger drag is a pan, not a shove.
    if (a.dx.abs() > a.dy.abs() * _kShoveMaxHorizontalRatio) return false;
    if (b.dx.abs() > b.dy.abs() * _kShoveMaxHorizontalRatio) return false;
    return true;
  }

  // The two toggles, read at the point of ACTION rather than gating the
  // recognizers.
  //
  // Disabling a recognizer instead would hand the gesture to whatever is behind
  // the map — a `scrollGesturesEnabled: false` map inside a ListView would
  // scroll the list when dragged, which is not what "the map does not pan"
  // means. Recognising it and doing nothing keeps the map opaque to input.
  bool get _panAllowed => widget.gestures.scrollGesturesEnabled;
  bool get _zoomAllowed => widget.gestures.zoomGesturesEnabled;

  /// Both toggles, following Android — Apple gates double-tap on its single
  /// zoom toggle, but a double tap is the gesture most likely to collide with
  /// an app's own, so it gets its own switch.
  bool get _doubleTapEnabled =>
      widget.onDoubleTapZoom != null &&
      _zoomAllowed &&
      widget.gestures.doubleTapZoomEnabled;

  // Double-tap state, tracked on the RAW LISTENER rather than through a
  // DoubleTapGestureRecognizer.
  //
  // Putting one in the GestureDetector alongside onScaleStart/Update works, and
  // costs something this codebase has already paid for once: with both in the
  // arena, a drag made of a SINGLE move event followed by release stops panning,
  // because the scale recogniser has not been declared the winner when the
  // pointer goes up and Flutter does not replay the move. Real drags produce a
  // move per frame so it does not show on a device — which is exactly what makes
  // it the kind of gesture regression that ships (CLAUDE.md §11). Recognising it
  // here perturbs no arena at all.
  Offset? _tapDownPos;
  int _tapDownUs = 0;
  Offset? _lastTapPos;
  int _lastTapUs = 0;
  bool _tapMoved = false;

  void _onDoubleTap(Offset anchor) {
    // Inertia from a preceding pan would fight the ease and land somewhere
    // neither asked for.
    _stopInertia();
    _reportReason(MapCameraChangeReason.gestureZoomIn);
    unawaited(widget.onDoubleTapZoom!(anchor).whenComplete(_endReasons));
  }

  void _onScaleUpdate(ScaleUpdateDetails details) {
    // A secondary-button / ctrl drag is handled entirely on the raw Listener
    // (see [_isRotateDrag]). The scale recognizer still receives it, so without
    // this the map would pan underneath the rotation.
    if (_dragRotatePointer != null) return;

    final focal = details.localFocalPoint;
    final dx = focal.dx - _lastFocalPoint.dx;
    final dy = focal.dy - _lastFocalPoint.dy;
    _lastFocalPoint = focal;

    final rotator = widget.rotator;

    // Unwrap this frame's rotation and accumulate our own total; see
    // [_lastRawRotation] for why the reported value cannot be used directly.
    final rotationDelta = _normalizeAngle(details.rotation - _lastRawRotation);
    _lastRawRotation = details.rotation;
    _rotationAccum += rotationDelta;

    // --- latch the mode on the first threshold crossing ----------------------
    if (_mode == _GestureMode.none && rotator != null) {
      if (widget.gestures.tiltGesturesEnabled && _isShove(details)) {
        _mode = _GestureMode.shove;
      } else if (widget.gestures.rotateGesturesEnabled &&
          _rotationAccum.abs() > _kRotateDeadzoneDegrees * math.pi / 180) {
        _mode = _GestureMode.rotate;
        // Freeze the anchor at the latch. _zoomAnchor keeps tracking the focal
        // while a gesture is not scaling, so reading it per-frame would rotate
        // about a drifting point and make the map lurch.
        _rotateAnchor = _zoomAnchor;
      }
    }

    if (_mode == _GestureMode.shove && rotator != null) {
      // Both fingers moved together; use the mean travel since the last sample.
      final ids = _pointers.keys.toList();
      final a = _pointers[ids[0]]! - (_shoveOrigin[ids[0]] ?? Offset.zero);
      final b = _pointers[ids[1]]! - (_shoveOrigin[ids[1]] ?? Offset.zero);
      final meanDy = (a.dy + b.dy) / 2;
      _shoveOrigin
        ..clear()
        ..addAll(_pointers);
      if (meanDy != 0) {
        // Fingers moving UP increase pitch (SDK convention). No Dart-side
        // clamp — the engine clamps to 0..60.
        _reportReason(MapCameraChangeReason.gestureTilt);
        rotator.pitchBy(-_kShoveDegreesPerPixel * meanDy);
      }
      // A shove must not also pan or zoom; the SDK disables move while shoving.
      return;
    }

    if (_mode == _GestureMode.rotate && rotator != null) {
      // Positive is a clockwise on-screen twist, which is the convention the C
      // shim takes; the bearing sign lives there, not here.
      if (rotationDelta != 0) {
        final anchor = _rotateAnchor;
        _reportReason(MapCameraChangeReason.gestureRotate);
        rotator.rotateBy(rotationDelta * 180 / math.pi, anchor.dx, anchor.dy);
      }
      // Fall through: a twist still zooms if the fingers also spread, which is
      // how every native map behaves. It must not PAN, which the `zooming`
      // branch below already prevents.
    }

    // NOTE: `none` is NOT latched to panZoom here. Pan and zoom are the default
    // behaviour and run while the mode is still undecided, so rotate and shove
    // stay able to take over the moment they cross their thresholds. Latching
    // panZoom on the first update — when rotation is necessarily still ~0 —
    // makes rotation permanently unreachable.

    // A *scaling* gesture is a zoom (pinch) — detect by scale change, NOT by finger
    // count: a two-finger drag with scale ≈ 1 is a pan and should still fling.
    final zooming = (details.scale - 1.0).abs() > 0.02;

    // A TOUCH pinch (real fingers on a screen, not a trackpad pan-zoom) follows
    // the fingers while it zooms: the point that was under them stays under
    // them, so moving both fingers after a pinch pans the map. That is every
    // native map's behaviour, and it is what the frozen trackpad anchor below
    // broke on iOS — once the scale had changed, a two-finger move did nothing.
    // A twist keeps its own frozen anchor, so rotate mode does not pan.
    final touchPinch =
        !_inTrackpadPanZoom &&
        _pointers.length >= 2 &&
        _mode != _GestureMode.rotate;

    if (zooming && touchPinch) {
      _gestureHadScale = true;
      // Pan first, then zoom about the LIVE focal: the content under the
      // previous focal moves to the new one, and scaling about it keeps it
      // there. No velocity tracking — a gesture that zoomed never flings.
      _zoomAnchor = focal;
      if (_panAllowed && (dx != 0 || dy != 0)) {
        _reportReason(MapCameraChangeReason.gesturePan);
        widget.handler.moveBy(dx, dy);
      }
    } else if (zooming) {
      _gestureHadScale = true;
      // Freeze the zoom anchor: do NOT pan by the focal delta while zooming. On
      // Windows/Linux trackpads the focal centroid drifts as the fingers spread,
      // and applying that drift as a pan (plus a moving zoom anchor) slid the map
      // away from the cursor (see [_zoomAnchor]).
    } else {
      // Pure pan (or pre-pinch): track the focal so the zoom anchor is the point
      // under the gesture right before the pinch starts, and pan by the delta.
      // Apply the pan gain (Linux trackpad only — see [_panGain]) so the map tracks
      // the fingers 1:1; scale the velocity too so the release fling matches.
      _zoomAnchor = focal;
      final gain = _panGain;
      final pdx = dx * gain;
      final pdy = dy * gain;
      if (_panAllowed && (pdx != 0 || pdy != 0)) {
        _reportReason(MapCameraChangeReason.gesturePan);
        widget.handler.moveBy(pdx, pdy);
      }
      // Track a smoothed drag velocity for the release fling — only for a pure
      // pan, so a zoom's focal drift never becomes pan velocity.
      final nowUs = _clock.elapsedMicroseconds;
      final dt = (nowUs - _lastMoveUs) / 1e6;
      _lastMoveUs = nowUs;
      if (dt > 0 && dt < 0.1) {
        // Floor dt to one frame so a sub-ms burst can't turn a small move into a
        // huge instantaneous speed (see [_minVelocitySampleDt]); a real fast flick
        // still reports its true speed (large pdx over a real frame).
        final measuredDt = math.max(dt, _minVelocitySampleDt);
        final instant = Offset(pdx / measuredDt, pdy / measuredDt); // px/s
        const a = 0.6; // EMA weight toward the most recent sample
        _dragVelocity = _dragVelocity * (1 - a) + instant * a;
      }
    }

    if (details.scale > 0) {
      final relative = details.scale / _lastScale;
      if (relative != 1.0) {
        // Zoom about the real cursor position, not the gesture focal: a trackpad
        // pinch's focal carries GTK's bogus initial pan offset so it sits ~tens of
        // px off the cursor. The live pointer position (hover/move-tracked) is on
        // the cursor; on macOS cursor == focal so this is equivalent. Fall back to
        // the frozen focal anchor if no pointer position is known yet, or when
        // this is a real multi-touch pinch, where there is no cursor to speak of
        // and [_lastPointerPos] would alternate between the fingers — see
        // [_anchorOnCursor].
        //
        // TODO(pinch-zoom): smooth / springy pinch-to-zoom is not implemented yet
        // (a missing feature, not a bug). The pinch applies the raw per-frame
        // `scaleBy` directly, so the zoom tracks the gesture 1:1 with no
        // interpolation toward the target and no release momentum — unlike the pan
        // fling below. Add gesture interpolation + a zoom-release inertia/spring so
        // the zoom eases and settles smoothly.
        final anchor = (_anchorOnCursor && _lastPointerPos != Offset.zero)
            ? _lastPointerPos
            : _zoomAnchor;
        if (_zoomAllowed) {
          _reportReason(MapCameraChangeReason.gesturePinch);
          widget.handler.scaleBy(relative, anchor.dx, anchor.dy);
        }
      }
      _lastScale = details.scale;
    }
  }

  void _onScaleEnd(ScaleEndDetails details) {
    // The fingers are up. If the pan flings, the fling carries its reasons on
    // until the glide stops (see [_inertiaHoldsReasons]); otherwise the gesture
    // ends here.
    if (!_startInertia()) _endReasons();
  }

  /// Starts the release fling if the pan earned one; false if it did not.
  bool _startInertia() {
    // Pan inertia only. Never fling a gesture that zoomed (its focal drift isn't a
    // pan flick) — that was the "map also moves when zoomed" funkiness. A two-finger
    // *pan* (no scale change) still flings. Fling only if released while still moving
    // (not after a pause) and fast enough, using our tracked velocity, not the
    // unreliable details.velocity.
    if (_gestureHadScale) return false;
    // A map that does not pan does not glide either; without this the drag is
    // ignored and then the release slides it anyway.
    if (!_panAllowed) return false;
    final sinceMoveUs = _clock.elapsedMicroseconds - _lastMoveUs;
    if (sinceMoveUs > 100000) return false; // released after a pause → no fling
    var velocity = _dragVelocity;
    final speed = velocity.distance;
    if (speed < _inertiaStartSpeed) return false;
    // Cap the release speed (belt-and-braces with the dt floor).
    if (speed > _inertiaMaxSpeed) {
      velocity = velocity * (_inertiaMaxSpeed / speed);
    }
    // SDK fling model: derive the animation duration and the glide offset from the
    // release speed, then ease the camera by that offset (below). Both scale with
    // speed, so a harder flick glides farther and longer.
    final durationMs =
        (velocity.distance / _flingTimeDivisor + _flingBaseTimeMs).clamp(
          _flingBaseTimeMs,
          _flingMaxTimeMs,
        );
    var offset = velocity * (durationMs / 1000.0 * _flingOffsetFactor);
    final distance = offset.distance;
    if (distance > _flingMaxDistance) {
      offset = offset * (_flingMaxDistance / distance); // hard max glide
    }
    _flingOffset = offset;
    _flingDurationMs = durationMs;
    _flingApplied = Offset.zero;
    // Reuse a single Ticker for the State's life — SingleTickerProviderStateMixin
    // forbids creating a second one, so a per-fling createTicker() throws on the
    // second pan-release. Stop (no-op if idle) then restart from elapsed zero.
    // The glide moves the map because of the pan: keep reporting it.
    _reportReason(MapCameraChangeReason.gesturePan);
    _inertiaHoldsReasons = true;
    (_inertiaTicker ??= createTicker(_onInertiaTick))
      ..stop()
      ..start();
    return true;
  }

  void _onInertiaTick(Duration elapsed) {
    final t = (elapsed.inMicroseconds / 1000.0 / _flingDurationMs).clamp(
      0.0,
      1.0,
    );
    // Decelerating ease (≈ the SDK's fling curve): the glide starts near the
    // release speed and slows to a stop over the duration.
    final eased = Curves.easeOutCubic.transform(t);
    final target = _flingOffset * eased;
    final delta = target - _flingApplied;
    _flingApplied = target;
    if (delta.dx != 0 || delta.dy != 0) {
      widget.handler.moveBy(delta.dx, delta.dy);
    }
    if (t >= 1.0) _stopInertia();
  }

  @override
  void dispose() {
    GestureBinding.instance.pointerRouter.removeGlobalRoute(
      _globalPointerRoute,
    );
    widget.motionStops?.removeListener(_stopInertia);
    _inertiaTicker?.stop();
    _inertiaTicker?.dispose();
    // A map unmounted mid-gesture or mid-fling must not leave its controller
    // reporting a move that will never end.
    _endReasons();
    super.dispose();
  }

  // True when [globalPos] hit-tests to this map's gesture box (so the normal
  // Listener/GestureDetector path will handle it and the global route must not).
  bool _hits(RenderBox box, Offset globalPos, int viewId) {
    final result = HitTestResult();
    WidgetsBinding.instance.hitTestInView(result, globalPos, viewId);
    for (final entry in result.path) {
      if (entry.target == box) return true;
    }
    return false;
  }

  // See [_blockedPanZoom]: drive the map from a global route when the embedder
  // reports a STALE pointer position (see [_globalCursorPos]) — the event
  // hit-tests somewhere the cursor no longer is, so the map's own gesture layer
  // never sees a gesture the user is making over the map.
  //
  // The gate is the TRUE CURSOR, and it is load-bearing: this route is the one
  // thing here that can override the arbitration everything else obeys, so it
  // must only fire where the cursor is genuinely over the map. It used to fire
  // on `mapRect.contains(cursor)` — anywhere within the map's BOX, overlays
  // included — which quietly made the map win over every panel above it. That
  // was the whole of the reported bug: scrolling or two-fingering over a
  // control drove the map, and no amount of blocking in the widget tree could
  // stop it, because this route does not consult the widget tree.
  void _globalPointerRoute(PointerEvent event) {
    // Track the true cursor everywhere (the global route sees hovers over overlays
    // too); pan-zoom/scroll positions can be stale on Linux.
    if (event is PointerHoverEvent || event is PointerMoveEvent) {
      _globalCursorPos = event.position;
    }
    final isPanZoom =
        event is PointerPanZoomStartEvent ||
        event is PointerPanZoomUpdateEvent ||
        event is PointerPanZoomEndEvent;
    if (!isPanZoom && event is! PointerScrollEvent) return;

    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final origin = box.localToGlobal(Offset.zero);
    final cursor = _globalCursorPos ?? event.position; // prefer the true cursor

    if (event is PointerPanZoomStartEvent) {
      // If the event itself routes to the map, the local path handles it — stay out.
      if (_hits(box, event.position, event.viewId)) {
        _blockedPanZoom = false;
        return;
      }
      // Else take over ONLY if the true cursor hit-tests to the map: the
      // position was stale, and the gesture really is over the map. If the
      // cursor is over an overlay, that overlay owns the pixel and the map does
      // nothing — two fingers over a panel scroll the panel.
      if (!_hits(box, cursor, event.viewId)) {
        _blockedPanZoom = false;
        return;
      }
      _blockedPanZoom = true;
      _stopInertia();
      _inTrackpadPanZoom = true;
      _blockedLastScale = 1;
      _blockedLastRotation = 0;
      _blockedRotationAccum = 0;
      // Always the cursor: we only get here when it hit-tests to the map.
      _blockedAnchor = cursor - origin;
    } else if (event is PointerPanZoomUpdateEvent) {
      if (!_blockedPanZoom) return;
      final zooming = (event.scale - 1.0).abs() > 0.02;
      if (!zooming) {
        final pdx = event.panDelta.dx * _panGain;
        final pdy = event.panDelta.dy * _panGain;
        if (_panAllowed && (pdx != 0 || pdy != 0)) {
          _reportReason(MapCameraChangeReason.gesturePan);
          widget.handler.moveBy(pdx, pdy);
        }
      }
      if (event.scale > 0) {
        final relative = event.scale / _blockedLastScale;
        if (_zoomAllowed && relative != 1.0) {
          _reportReason(MapCameraChangeReason.gesturePinch);
          widget.handler.scaleBy(
            relative,
            _blockedAnchor.dx,
            _blockedAnchor.dy,
          );
        }
        _blockedLastScale = event.scale;
      }
      // Forward rotation too. PointerPanZoomUpdateEvent carries it (a macOS
      // trackpad twist), and dropping it here would reproduce exactly the bug
      // class this fallback exists for: a gesture that works over the map but
      // silently does nothing once an overlay covers the cursor.
      final rotator = widget.rotator;
      if (rotator != null && widget.gestures.rotateGesturesEnabled) {
        final deltaRadians = _normalizeAngle(
          event.rotation - _blockedLastRotation,
        );
        _blockedRotationAccum += deltaRadians;
        if (_blockedRotationAccum.abs() >
                _kRotateDeadzoneDegrees * math.pi / 180 &&
            deltaRadians != 0) {
          _reportReason(MapCameraChangeReason.gestureRotate);
          rotator.rotateBy(
            deltaRadians * 180 / math.pi,
            _blockedAnchor.dx,
            _blockedAnchor.dy,
          );
        }
        _blockedLastRotation = event.rotation;
      }
    } else if (event is PointerPanZoomEndEvent) {
      // Only a gesture this route drove ends here. Every pan-zoom end in the
      // app passes through every map's global route, after the scale
      // recogniser: ending the reasons unconditionally ended them for a
      // trackpad pan the local path had just turned into a fling, so the
      // glide reported no gesture and a map linked to this one stopped.
      if (!_blockedPanZoom) return;
      _blockedPanZoom = false;
      _inTrackpadPanZoom = false;
      _endReasons();
    } else if (event is PointerScrollEvent) {
      // Local path handles it when the event routes to the map — and that path
      // goes through PointerSignalResolver, so anything above the map that
      // claims the signal beats us there. Here we are the ONLY handler, so the
      // true-cursor gate is what keeps an overlay's wheel from reaching the map.
      if (_hits(box, event.position, event.viewId)) return;
      if (!_hits(box, cursor, event.viewId)) return;
      _stopInertia();
      final anchor = cursor - origin;
      final factor = math.pow(2.0, -event.scrollDelta.dy / 120.0).toDouble();
      if (_zoomAllowed && factor != 1.0) {
        // A wheel notch is a whole gesture: report it and end it at once, since
        // there is no release event to hang an end on.
        _reportReason(MapCameraChangeReason.gesturePinch);
        widget.handler.scaleBy(factor, anchor.dx, anchor.dy);
        _endReasons();
      }
    }
  }

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    // Through the RESOLVER, not directly.
    //
    // A pointer signal is offered to every Listener under the pointer, and
    // Flutter arbitrates with PointerSignalResolver: the first registrant wins,
    // and the hit-test path runs innermost-first, so whatever is ON TOP claims
    // it. Acting directly — as this used to — skips that entirely, so the map
    // zoomed whenever the wheel turned anywhere over it, including over a
    // dropdown, a panel or a button sitting above it. Scrollable does exactly
    // this; a map is no more entitled to a scroll than a list is.
    //
    // NOTE this only arbitrates among widgets the signal actually REACHES, and
    // it is the weaker of the two mechanisms: an overlay that hit-tests
    // opaquely stops the signal before it ever gets here, which is why apps
    // need nothing in their tree. This matters for the translucent case — a
    // Scrollable overlapping the map claims the signal and wins on its own
    // terms, and the map must not be able to outrank it.
    GestureBinding.instance.pointerSignalResolver.register(event, (resolved) {
      _handleScroll(resolved as PointerScrollEvent);
    });
  }

  void _handleScroll(PointerScrollEvent event) {
    {
      _stopInertia(); // a scroll-zoom cancels any in-flight pan glide
      // Scroll up (negative dy) zooms in, about the pointer.
      final factor = math.pow(2.0, -event.scrollDelta.dy / 120.0).toDouble();
      if (_zoomAllowed && factor != 1.0) {
        // A wheel notch is a whole gesture — start and end together, since a
        // scroll has no release event to hang an end on.
        _reportReason(MapCameraChangeReason.gesturePinch);
        widget.handler.scaleBy(
          factor,
          event.localPosition.dx,
          event.localPosition.dy,
        );
        _endReasons();
      }
    }
  }

  // A trackpad pan-zoom gesture brackets the synthesized scale gesture. Track that
  // we're in one so [_panGain] can scope the Linux pan correction to this path.
  // GTK warps the pointer to the gesture centroid right as a two-finger gesture
  // begins, firing one spurious large-delta hover just before this. That moved the
  // pinch zoom anchor off the cursor (worse after a pan, where the fingers land
  // further from the cursor). If the last hover was such a jump, restore the
  // pre-warp position so the zoom anchors where the cursor actually is. Gated to
  // trackpad pan-zoom starts, so a real fast mouse move is never affected.
  static const double _kPointerWarpThreshold = 60; // logical px in one hover

  void _onPanZoomStart(PointerPanZoomStartEvent e) {
    _inTrackpadPanZoom = true;
    if ((_lastPointerPos - _prevPointerPos).distance > _kPointerWarpThreshold) {
      _lastPointerPos = _prevPointerPos;
    }
  }

  void _onPanZoomEnd(PointerPanZoomEndEvent e) {
    _inTrackpadPanZoom = false;
  }

  // Track the live cursor so the pinch can zoom about it (see [_lastPointerPos]).
  void _onPointerHover(PointerHoverEvent e) {
    _prevPointerPos = _lastPointerPos;
    _lastPointerPos = e.localPosition;
  }

  // A mouse can neither twist nor shove, so without a drag path rotation is
  // unreachable on Windows, Linux and macOS-with-a-mouse. Follows gl-js's
  // DragRotateHandler: secondary button (or ctrl + primary), horizontal drives
  // bearing and vertical drives pitch.
  //
  // Deliberately on the raw Listener rather than the GestureDetector:
  // `onScaleStart` fires for a secondary drag too, so routing it through the
  // gesture recognizer would pan the map underneath the rotation.
  bool _isRotateDrag(PointerDownEvent e) =>
      widget.rotator != null &&
      (widget.gestures.rotateGesturesEnabled ||
          widget.gestures.tiltGesturesEnabled) &&
      (e.buttons & kSecondaryMouseButton != 0 ||
          (e.buttons & kPrimaryMouseButton != 0 &&
              HardwareKeyboard.instance.isControlPressed));

  void _onPointerDown(PointerDownEvent e) {
    _pointers[e.pointer] = e.localPosition;
    _lastPointerPos = e.localPosition;
    // One finger only: a second pointer means a pinch, and a pinch that happens
    // to start twice quickly is not a double tap.
    if (_pointers.length == 1) {
      _tapDownPos = e.localPosition;
      _tapDownUs = _clock.elapsedMicroseconds;
      _tapMoved = false;
    } else {
      _tapDownPos = null;
      _lastTapPos = null;
    }
    if (_dragRotatePointer == null && _isRotateDrag(e)) {
      _dragRotatePointer = e.pointer;
      _dragRotateLast = e.localPosition;
      _stopInertia();
    }
  }

  void _onPointerMove(PointerMoveEvent e) {
    _pointers[e.pointer] = e.localPosition;
    _lastPointerPos = e.localPosition;
    final downAt = _tapDownPos;
    if (downAt != null && (e.localPosition - downAt).distance > _kTapSlop) {
      _tapMoved = true; // a drag, not a tap
    }

    if (e.pointer == _dragRotatePointer) {
      final rotator = widget.rotator;
      final delta = e.localPosition - _dragRotateLast;
      _dragRotateLast = e.localPosition;
      if (rotator == null) return;
      if (widget.gestures.rotateGesturesEnabled && delta.dx != 0) {
        // Dragging RIGHT turns the content clockwise, matching gl-js.
        _reportReason(MapCameraChangeReason.gestureRotate);
        rotator.rotateBy(
          delta.dx * _kDragRotateDegreesPerPixel,
          _lastPointerPos.dx,
          _lastPointerPos.dy,
        );
      }
      if (widget.gestures.tiltGesturesEnabled && delta.dy != 0) {
        // Dragging UP tilts toward the horizon.
        _reportReason(MapCameraChangeReason.gestureTilt);
        rotator.pitchBy(-delta.dy * _kDragPitchDegreesPerPixel);
      }
    }
  }

  void _onPointerUp(PointerUpEvent e) {
    _pointers.remove(e.pointer);
    if (e.pointer == _dragRotatePointer) {
      _dragRotatePointer = null;
      _endReasons(); // the secondary-drag rotate ends with its own pointer
    }
    _settleTap(e.localPosition);
  }

  /// Completes a tap, and fires the zoom when it is the second of a pair.
  ///
  /// A tap counts only if the pointer never travelled past the slop and no
  /// other finger was down — so a pinch, a pan and a rotate drag can none of
  /// them become one, however quickly they are repeated.
  void _settleTap(Offset at) {
    final downAt = _tapDownPos;
    _tapDownPos = null;
    if (downAt == null || _tapMoved || _dragRotatePointer != null) {
      _lastTapPos = null;
      return;
    }
    final nowUs = _clock.elapsedMicroseconds;
    final previous = _lastTapPos;
    if (previous != null &&
        nowUs - _lastTapUs <= _kDoubleTapWindowUs &&
        (at - previous).distance <= _kTapSlop) {
      _lastTapPos = null; // a triple tap is two gestures, not three
      if (_doubleTapEnabled) _onDoubleTap(at);
      return;
    }
    _lastTapPos = at;
    _lastTapUs = nowUs;
    // Silences the unused-field warning while keeping the down time recorded:
    // it is what a future long-press recogniser will read.
    assert(_tapDownUs >= 0);
  }

  void _onPointerCancel(PointerCancelEvent e) {
    _pointers.remove(e.pointer);
    _tapDownPos = null;
    _lastTapPos = null;
    if (e.pointer == _dragRotatePointer) {
      _dragRotatePointer = null;
      _endReasons();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerSignal: _onPointerSignal,
      onPointerPanZoomStart: _onPanZoomStart,
      onPointerPanZoomEnd: _onPanZoomEnd,
      onPointerHover: _onPointerHover,
      onPointerDown: _onPointerDown,
      onPointerMove: _onPointerMove,
      onPointerUp: _onPointerUp,
      onPointerCancel: _onPointerCancel,
      child: GestureDetector(
        onScaleStart: _onScaleStart,
        onScaleUpdate: _onScaleUpdate,
        onScaleEnd: _onScaleEnd,
        child: widget.child,
      ),
    );
  }
}

/// A tap on the map — [MapLibreMap.onTap].
///
/// Both coordinates, deliberately. gl-js's `click` carries `lngLat` AND
/// `point` for the same reason: the geographic point is what you show the user,
/// and the screen point is what you hit-test with. Reporting only the first
/// left an app no supported way to ask what it had tapped.
@immutable
final class MapTapEvent {
  const MapTapEvent({required this.point, required this.screenPoint});

  /// Where on the map, geographically.
  final LatLng point;

  /// Where in the widget, in logical points with a top-left origin — the space
  /// [MapLibreStyleController.queryRenderedFeaturesAt] takes.
  final Offset screenPoint;

  @override
  bool operator ==(Object other) =>
      other is MapTapEvent &&
      other.point == point &&
      other.screenPoint == screenPoint;

  @override
  int get hashCode => Object.hash(point, screenPoint);

  @override
  String toString() => 'MapTapEvent($point at $screenPoint)';
}
