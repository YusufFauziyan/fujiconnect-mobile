// Main for tool/ricoh_check.sh: renders a photo with the given look through `Pipeline` (the exact
// PIPELINE block of ios/Runner/AppDelegate.swift) and writes the result plus its masks.
// Args: <photo> <args.json> <out.jpg> <maxSide>
let argv = CommandLine.arguments
let ctx = CIContext()

/// JSON → the channel's types: numbers stay NSNumber, `curveLut` byte lists become Data.
func plain(_ v: Any) -> Any {
  if let d = v as? [String: Any] {
    var out: [String: Any] = [:]
    for (k, x) in d {
      if k == "curveLut", let bytes = x as? [NSNumber] { out[k] = Data(bytes.map { $0.uint8Value }) } else { out[k] = plain(x) }
    }
    return out
  }
  return v
}

guard let photo = CIImage(contentsOf: URL(fileURLWithPath: argv[1]), options: [.applyOrientationProperty: true]),
  let json = try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: argv[2]))),
  let args = plain(json) as? [String: Any]
else { fatalError("usage: <photo> <args.json> <out.jpg> <maxSide>") }

var up = Pipeline.fit(photo, maxSide: CGFloat(Double(argv[4]) ?? 1600)) // the editor previews at ~1600 px
var t = Date()
let masks = Pipeline.detect(up, context: ctx)
// "erase" strokes in the args: run the MI-GAN eraser (MIGAN=<path to .mlmodelc>, default the app's asset).
let strokes = Pipeline.EraseStroke.list(args["erase"])
if !strokes.isEmpty {
  let path = ProcessInfo.processInfo.environment["MIGAN"] ?? "assets/models/MIGAN.mlmodelc"
  let model = try! MLModel(contentsOf: URL(fileURLWithPath: path))
  t = Date()
  up = Pipeline.erase(up, strokes: strokes, model: model, context: ctx)
  print(String(format: "erase: %.2fs", Date().timeIntervalSince(t)))
}
print(String(format: "detect: %.2fs, person %@", Date().timeIntervalSince(t), masks == nil ? "NOT found" : "found"))
t = Date()
let out = Pipeline.render(up, args, regions: Pipeline.Regions(args), masks: masks)
guard let data = Pipeline.jpeg(out, context: ctx, quality: 0.92) else { fatalError("render failed") }
try! data.write(to: URL(fileURLWithPath: argv[3]))
print(String(format: "render: %.2fs -> %@", Date().timeIntervalSince(t), argv[3]))
if let m = masks?.scaled(to: up.extent) {
  let base = argv[3].replacingOccurrences(of: ".jpg", with: "")
  try! Pipeline.jpeg(m.person, context: ctx, quality: 0.9)!.write(to: URL(fileURLWithPath: base + "_person.jpg"))
  try! Pipeline.jpeg(m.skin, context: ctx, quality: 0.9)!.write(to: URL(fileURLWithPath: base + "_skin.jpg"))
}
