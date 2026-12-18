/// CAD file format support.
///
/// DWG / DXF / DWT / DWS are decoded and rendered **offline inside the app**
/// using the bundled LibreDWG WebAssembly + Canvas2D engine
/// (`assets/cad_viewer/`), served via loopback HTTP by `CadAssetServer`.
///
/// Other proprietary or 3D exchange formats (DWF, DGN, STEP, IGES, STL, etc.)
/// are discovered by the device scanner and can be handed off to an installed
/// professional CAD viewer via FileProvider.
library;

/// Extensions rendered directly inside the app.
const Set<String> inAppCadExtensions = <String>{'dwg', 'dxf', 'dwt', 'dws'};

/// All CAD extensions recognized during device scanning and file opening.
const List<String> cadExtensions = <String>[
  'dwg',
  'dxf',
  'dwt',
  'dws',
  'dwf',
  'dwfx',
  'dgn',
  'ifc',
  'step',
  'stp',
  'iges',
  'igs',
  'sat',
  'stl',
  'obj',
];
