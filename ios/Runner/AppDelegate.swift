import CoreImage
import CoreML
import Flutter
import ImageIO
import Photos
import UIKit
import Vision

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  // Like Photos: one caching manager, and assets kept from the last listing so a thumbnail request
  // never queries the photo library database again.
  private let imageManager = PHCachingImageManager()
  private var assetsById: [String: PHAsset] = [:]
  private let assetsLock = NSLock()

  private func asset(_ id: String) -> PHAsset? {
    assetsLock.lock()
    let cached = assetsById[id]
    assetsLock.unlock()
    return cached ?? PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject
  }

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let channel = FlutterMethodChannel(
      name: "dev.fujiconnect/gallery",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "listPhotos", "listPhotoEntries":
        let withMeta = call.method == "listPhotoEntries"
        let fetchImages = {
          let opts = PHFetchOptions()
          opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
          let fetched = PHAsset.fetchAssets(with: .image, options: opts)
          var byId: [String: PHAsset] = [:]
          byId.reserveCapacity(fetched.count)
          fetched.enumerateObjects { asset, _, _ in byId[asset.localIdentifier] = asset }
          self.assetsLock.lock()
          self.assetsById = byId
          self.assetsLock.unlock()
          if withMeta {
            var items: [[String: Any]] = []
            // "Recently saved" order comes from the documented Recently Added smart album (shown as
            // Recently Saved on iOS 18): `recent` is 0 for the photo saved last, 1 before it, ... and -1
            // for photos not in it. `added` is the save date when PhotoKit fills it in (undocumented
            // `addedDate`, often not loaded) and 0 otherwise; it's only used for day headers.
            let addedSel = NSSelectorFromString("addedDate")
            func addedDate(_ a: PHAsset) -> Date? {
              a.responds(to: addedSel) ? (a.value(forKey: "addedDate") as? Date) : nil
            }
            var recent: [String: Int] = [:]
            if let album = PHAssetCollection.fetchAssetCollections(
              with: .smartAlbum, subtype: .smartAlbumRecentlyAdded, options: nil
            ).firstObject {
              let inAlbum = PHAsset.fetchAssets(in: album, options: nil)
              let n = inAlbum.count
              // Albums list oldest first; flip that only if the save dates say otherwise.
              var newestFirst = false
              if n > 1, let first = inAlbum.firstObject.flatMap(addedDate),
                let last = inAlbum.lastObject.flatMap(addedDate)
              {
                newestFirst = first > last
              }
              inAlbum.enumerateObjects { a, i, _ in recent[a.localIdentifier] = newestFirst ? i : n - 1 - i }
            }
            fetched.enumerateObjects { asset, _, _ in
              items.append([
                "id": asset.localIdentifier,
                "ts": Int(asset.creationDate?.timeIntervalSince1970 ?? 0),
                "added": addedDate(asset).map { Int($0.timeIntervalSince1970) } ?? 0,
                "recent": recent[asset.localIdentifier] ?? -1,
              ])
            }
            DispatchQueue.main.async { result(items) }
          } else {
            var ids: [String] = []
            fetched.enumerateObjects { asset, _, _ in
              ids.append(asset.localIdentifier)
            }
            DispatchQueue.main.async { result(ids) }
          }
        }
        if #available(iOS 14, *) {
          PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
            guard status == .authorized || status == .limited else {
              DispatchQueue.main.async {
                result(FlutterError(code: "denied", message: "Photo library permission denied.", details: nil))
              }
              return
            }
            fetchImages()
          }
        } else {
          PHPhotoLibrary.requestAuthorization { status in
            guard status == .authorized else {
              DispatchQueue.main.async {
                result(FlutterError(code: "denied", message: "Photo library permission denied.", details: nil))
              }
              return
            }
            fetchImages()
          }
        }
      case "loadImage":
        guard
          let args = call.arguments as? [String: Any],
          let id = args["id"] as? String
        else {
          result(FlutterError(code: "args", message: "Missing asset id.", details: nil))
          return
        }
        let maxSize = (args["maxSize"] as? Int) ?? 320
        guard let asset = self.asset(id) else {
          result(FlutterError(code: "not_found", message: "Photo not found.", details: nil))
          return
        }
        let reqOpts = PHImageRequestOptions()
        reqOpts.deliveryMode = .highQualityFormat
        // Grid thumbnails come from the on-device cache only (no iCloud downloads, like Photos);
        // the viewer and Save may fetch the full photo from iCloud.
        let isThumb = maxSize > 0 && maxSize <= 512
        reqOpts.isNetworkAccessAllowed = !isThumb
        reqOpts.resizeMode = .fast // nearest cached size, no exact resample
        let target = maxSize > 0 ? CGSize(width: maxSize, height: maxSize) : PHImageManagerMaximumSize
        self.imageManager.requestImage(
          for: asset,
          targetSize: target,
          contentMode: maxSize > 0 ? .aspectFill : .aspectFit,
          options: reqOpts
        ) { image, _ in
          // Encode off the main thread: a screen of thumbnails would otherwise stall scrolling.
          DispatchQueue.global(qos: .userInitiated).async {
            guard let image, let data = image.jpegData(compressionQuality: isThumb ? 0.7 : 0.96) else {
              DispatchQueue.main.async {
                result(FlutterError(code: "encode", message: "Could not load image.", details: nil))
              }
              return
            }
            DispatchQueue.main.async { result(FlutterStandardTypedData(bytes: data)) }
          }
        }
      case "facesPending", "scanFaces", "faceGroups", "mergePeople", "unmergePerson":
        let args = (call.arguments as? [String: Any]) ?? [:]
        let ids = (args["ids"] as? [String]) ?? []
        FaceStore.queue.async {
          if FaceIndex.model == nil { FaceIndex.model = AppDelegate.faceModel }
          let out: Any?
          switch call.method {
          case "facesPending": out = ids.filter { FaceStore.byPhoto[$0] == nil }
          case "scanFaces":
            var done: [String] = []
            if let images = args["images"] as? [String: FlutterStandardTypedData] {
              // Drive thumbnails: already upright JPEGs.
              for (id, data) in images {
                guard let src = CGImageSourceCreateWithData(data.data as CFData, nil),
                  let cg = CGImageSourceCreateImageAtIndex(src, 0, nil)
                else { continue }
                FaceStore.record(id, FaceIndex.faces(in: cg))
                done.append(id)
              }
            } else {
              for id in ids {
                guard let cg = self.uprightThumb(id) else { continue }  // iCloud only: try another time
                FaceStore.record(id, FaceIndex.faces(in: cg))
                done.append(id)
              }
            }
            out = done
          default:
            if call.method == "mergePeople", let a = args["a"] as? String, let b = args["b"] as? String {
              FaceStore.merge(ids, a, b)
            }
            if call.method == "unmergePerson", let key = args["key"] as? String { FaceStore.unmerge(ids, key) }
            FaceStore.saveIfNeeded()
            out = FaceStore.groups(ids)
          }
          DispatchQueue.main.async { result(out) }
        }
      case "ownedInLibrary":
        let items = ((call.arguments as? [String: Any])?["items"] as? [[Any]]) ?? []
        DispatchQueue.global(qos: .utility).async {
          let found = AppDelegate.ownedInLibrary(items)
          DispatchQueue.main.async { result(found) }
        }
      case "openUrl":
        if let s = (call.arguments as? [String: Any])?["url"] as? String, let url = URL(string: s) {
          UIApplication.shared.open(url)
        }
        result(nil)
      case "getAssetMeta":
        guard
          let args = call.arguments as? [String: Any],
          let id = args["id"] as? String
        else {
          result(FlutterError(code: "args", message: "Missing asset id.", details: nil))
          return
        }
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil)
        guard let asset = assets.firstObject else {
          result(FlutterError(code: "not_found", message: "Photo not found.", details: nil))
          return
        }
        let opt = PHContentEditingInputRequestOptions()
        opt.isNetworkAccessAllowed = true
        asset.requestContentEditingInput(with: opt) { input, _ in
          var out: [String: Any] = [
            "width": asset.pixelWidth,
            "height": asset.pixelHeight,
          ]
          if let url = input?.fullSizeImageURL {
            if let vals = try? url.resourceValues(forKeys: [.fileSizeKey]), let sz = vals.fileSize {
              out["size"] = sz
            }
            out["name"] = url.lastPathComponent
            if let src = CGImageSourceCreateWithURL(url as CFURL, nil),
               let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
              if let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any],
                 let model = tiff[kCGImagePropertyTIFFModel] as? String {
                out["camera"] = model
              }
              if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] {
                if let isos = exif[kCGImagePropertyExifISOSpeedRatings] as? [Int], let first = isos.first {
                  out["iso"] = first
                }
                if let f = exif[kCGImagePropertyExifFNumber] as? Double {
                  out["aperture"] = f
                }
                if let exp = exif[kCGImagePropertyExifExposureTime] as? Double, exp > 0 {
                  out["shutter"] = exp < 1.0 ? "1/\(Int((1.0 / exp).rounded()))s" : "\(String(format: "%.1f", exp))s"
                }
                if let fl = exif[kCGImagePropertyExifFocalLength] as? Double {
                  out["focalLength"] = fl
                }
                if let lens = exif[kCGImagePropertyExifLensModel] as? String {
                  out["lens"] = lens
                }
              }
            }
          }
          DispatchQueue.main.async { result(out) }
        }
      case "compressImage":
        guard
          let args = call.arguments as? [String: Any],
          let typed = args["bytes"] as? FlutterStandardTypedData,
          let image = UIImage(data: typed.data)
        else {
          result(FlutterError(code: "args", message: "Invalid image bytes.", details: nil))
          return
        }
        // Width and height as a share of the original (0.25 = 25%).
        let scale = CGFloat(min(1.0, max(0.05, (args["scale"] as? Double) ?? 0.25)))
        let quality = CGFloat((args["quality"] as? Double) ?? 0.80)
        DispatchQueue.global(qos: .userInitiated).async {
          let orig = image.size
          let targetSize = CGSize(width: (orig.width * scale).rounded(), height: (orig.height * scale).rounded())
          // Scale 1: one point is one pixel. The default (screen scale, 3x) made every size the same.
          let format = UIGraphicsImageRendererFormat.default()
          format.scale = 1
          let resized = UIGraphicsImageRenderer(size: targetSize, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
          }
          let outData = resized.jpegData(compressionQuality: quality)
          DispatchQueue.main.async {
            if let outData = outData {
              result(FlutterStandardTypedData(bytes: outData))
            } else {
              result(FlutterError(code: "encode", message: "Compression failed.", details: nil))
            }
          }
        }
      case "applyAdjustments":
        guard
          let args = call.arguments as? [String: Any],
          let typed = args["bytes"] as? FlutterStandardTypedData,
          let baseImage = UIImage(data: typed.data),
          let raw = CIImage(image: baseImage)
        else {
          result(FlutterError(code: "args", message: "Invalid image bytes.", details: nil))
          return
        }
        let params = AppDelegate.plain(args) as? [String: Any] ?? [:]
        let maskKey = args["maskKey"] as? String // same key = same photo: detection runs once
        let maxSide = CGFloat((args["maxSide"] as? Int) ?? 0)
        let quality = CGFloat((args["quality"] as? Double) ?? 0.92)
        let orient = AppDelegate.cgOrientation(baseImage.imageOrientation)
        DispatchQueue.global(qos: .userInitiated).async {
          // Everything runs upright, so detection, regions and crop share one coordinate space.
          var up = raw.oriented(orient)
          let regions = Pipeline.Regions(params)
          // ponytail: detection stays on the un-erased photo; erasing a person leaves their mask stale.
          let masks = regions == nil ? nil : AppDelegate.masks(for: up, key: maskKey)
          up = AppDelegate.erased(up, params["erase"], key: maskKey)
          // Live previews while a slider moves render a smaller copy (blur sizes scale with it).
          if let work = args["workSide"] as? Int, work > 0 { up = Pipeline.fit(up, maxSide: CGFloat(work)) }
          var ci = Pipeline.render(up, params, regions: regions, masks: masks)
          if let c = params["crop"] as? [NSNumber], c.count == 4 {
            ci = Pipeline.crop(ci, c.map { CGFloat($0.doubleValue) })
          }
          if maxSide > 0 { ci = Pipeline.fit(ci, maxSide: maxSide) }
          let data = Pipeline.jpeg(ci, context: AppDelegate.ciContext, quality: quality)
          DispatchQueue.main.async {
            if let data = data {
              result(FlutterStandardTypedData(bytes: data))
            } else {
              result(FlutterError(code: "render", message: "Render failed.", details: nil))
            }
          }
        }
      case "eraseAvailable":
        DispatchQueue.global(qos: .userInitiated).async {
          let ok = AppDelegate.eraseModel != nil
          DispatchQueue.main.async { result(ok) }
        }
      case "saveToOriginal":
        // Replaces a library photo with the edited JPEG through PhotoKit's editing API: Photos keeps
        // the original, so the user can still choose Revert in the Photos app.
        guard
          let args = call.arguments as? [String: Any],
          let id = args["id"] as? String,
          let typed = args["bytes"] as? FlutterStandardTypedData,
          let edited = UIImage(data: typed.data)
        else {
          result(FlutterError(code: "args", message: "Missing photo or edited image.", details: nil))
          return
        }
        guard let asset = self.asset(id) else {
          result(FlutterError(code: "not_found", message: "Photo not found.", details: nil))
          return
        }
        let opt = PHContentEditingInputRequestOptions()
        opt.isNetworkAccessAllowed = true
        asset.requestContentEditingInput(with: opt) { input, _ in
          guard let input = input else {
            result(FlutterError(code: "edit", message: "This photo can't be edited.", details: nil))
            return
          }
          DispatchQueue.global(qos: .userInitiated).async {
            let output = PHContentEditingOutput(contentEditingInput: input)
            output.adjustmentData = PHAdjustmentData(
              formatIdentifier: "dev.fujiconnect.edit", formatVersion: "1", data: Data("FujiConnect".utf8))
            // Render upright: the edited file must not depend on an orientation tag.
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let upright = UIGraphicsImageRenderer(size: edited.size, format: format).image { _ in
              edited.draw(in: CGRect(origin: .zero, size: edited.size))
            }
            do {
              guard let jpeg = upright.jpegData(compressionQuality: 0.95) else { throw CocoaError(.fileWriteUnknown) }
              try jpeg.write(to: output.renderedContentURL)
            } catch {
              DispatchQueue.main.async {
                result(FlutterError(code: "write", message: "Could not write the edit.", details: nil))
              }
              return
            }
            PHPhotoLibrary.shared().performChanges({
              PHAssetChangeRequest(for: asset).contentEditingOutput = output
            }) { ok, error in
              DispatchQueue.main.async {
                if ok {
                  result(true)
                } else {
                  result(FlutterError(
                    code: "save", message: error?.localizedDescription ?? "Photos did not accept the edit.",
                    details: nil))
                }
              }
            }
          }
        }
      case "subjectMask":
        guard
          let args = call.arguments as? [String: Any],
          let typed = args["bytes"] as? FlutterStandardTypedData
        else {
          result(FlutterError(code: "args", message: "Missing photo bytes.", details: nil))
          return
        }
        // With a maskKey this runs (and caches) the detection applyAdjustments uses for that photo,
        // so the editor detects once when it opens. Without one: the old face/person mask.
        guard let maskKey = args["maskKey"] as? String else {
          DispatchQueue.global(qos: .userInitiated).async {
            let out = AppDelegate.subjectMask(typed.data)
            DispatchQueue.main.async { result(out) }
          }
          return
        }
        guard let image = UIImage(data: typed.data), let raw = CIImage(image: image) else {
          result(FlutterError(code: "args", message: "Invalid image bytes.", details: nil))
          return
        }
        let orient = AppDelegate.cgOrientation(image.imageOrientation)
        DispatchQueue.global(qos: .userInitiated).async {
          let found = AppDelegate.masks(for: raw.oriented(orient), key: maskKey) != nil
          DispatchQueue.main.async { result(["found": found]) }
        }
      case "encodeRgba":
        // Encodes an edited photo (raw RGBA from Flutter) as JPEG, off the main thread.
        guard
          let args = call.arguments as? [String: Any],
          let typed = args["bytes"] as? FlutterStandardTypedData,
          let width = args["width"] as? Int,
          let height = args["height"] as? Int
        else {
          result(FlutterError(code: "args", message: "Invalid pixels.", details: nil))
          return
        }
        let quality = CGFloat((args["quality"] as? Double) ?? 0.95)
        DispatchQueue.global(qos: .userInitiated).async {
          let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
          guard
            let provider = CGDataProvider(data: typed.data as CFData),
            let cg = CGImage(
              width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info, provider: provider, decode: nil,
              shouldInterpolate: false, intent: .defaultIntent),
            let data = UIImage(cgImage: cg).jpegData(compressionQuality: quality)
          else {
            DispatchQueue.main.async {
              result(FlutterError(code: "encode", message: "Could not encode the edited photo.", details: nil))
            }
            return
          }
          DispatchQueue.main.async { result(FlutterStandardTypedData(bytes: data)) }
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    let systemChannel = FlutterMethodChannel(
      name: "dev.fujiconnect/system",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    systemChannel.setMethodCallHandler { call, result in
      guard call.method == "openSettings" else {
        result(FlutterMethodNotImplemented)
        return
      }
      let target = (call.arguments as? [String: Any])?["target"] as? String ?? "app"
      let candidates: [String]
      switch target {
      case "wifi":
        candidates = ["App-prefs:root=WIFI", "prefs:root=WIFI", "App-Prefs:WIFI", "App-Prefs:root=WIFI"]
      case "bluetooth":
        candidates = ["App-prefs:root=Bluetooth", "prefs:root=Bluetooth", "App-Prefs:Bluetooth", "App-Prefs:root=Bluetooth"]
      default:
        candidates = [UIApplication.openSettingsURLString]
      }
      DispatchQueue.main.async {
        func tryNext(_ idx: Int) {
          guard idx < candidates.count, let url = URL(string: candidates[idx]) else {
            result(false)
            return
          }
          UIApplication.shared.open(url, options: [:]) { ok in
            if ok {
              result(true)
            } else {
              tryNext(idx + 1)
            }
          }
        }
        tryNext(0)
      }
    }
  }

  static let ciContext = CIContext()

  /// MI-GAN eraser model, bundled as a Flutter asset (precompiled .mlmodelc); nil before iOS 15.
  /// SFace face embedding for People (Apache-2.0, OpenCV Zoo); nil leaves People as "has a face" only.
  /// Keys of the photos ([key, capture time in epoch seconds, file name]) already in the library:
  /// an asset taken in the same second (±1) whose file name matches without the extension. The name
  /// check keeps a burst (many shots in one second) from all counting as owned.
  static func ownedInLibrary(_ items: [[Any]]) -> [String] {
    guard #available(iOS 14, *) else { return [] }
    let auth = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    guard auth == .authorized || auth == .limited else { return [] }
    var wanted: [Int: [(key: String, stem: String)]] = [:]
    for it in items {
      guard it.count == 3, let key = it[0] as? String, let t = (it[1] as? NSNumber)?.intValue,
        let name = it[2] as? String
      else { continue }
      let stem = (name as NSString).deletingPathExtension.lowercased()
      for d in -1...1 { wanted[t + d, default: []].append((key, stem)) }
    }
    guard !wanted.isEmpty else { return [] }
    var found = Set<String>()
    PHAsset.fetchAssets(with: .image, options: nil).enumerateObjects { a, _, _ in
      guard let d = a.creationDate, let cands = wanted[Int(d.timeIntervalSince1970)] else { return }
      let names = Set(PHAssetResource.assetResources(for: a).map {
        ($0.originalFilename as NSString).deletingPathExtension.lowercased()
      })
      for c in cands where names.contains(c.stem) { found.insert(c.key) }
    }
    return Array(found)
  }

  static let faceModel: MLModel? = {
    guard #available(iOS 15, *) else { return nil }
    let key = FlutterDartProject.lookupKey(forAsset: "assets/models/SFace.mlmodelc")
    guard let path = Bundle.main.path(forResource: key, ofType: nil) else { return nil }
    let config = MLModelConfiguration()
    config.computeUnits = .all
    do {
      return try MLModel(contentsOf: URL(fileURLWithPath: path), configuration: config)
    } catch {
      NSLog("SFace failed to load: \(error)")
      return nil
    }
  }()

  static let eraseModel: MLModel? = {
    guard #available(iOS 15, *) else { return nil }
    let key = FlutterDartProject.lookupKey(forAsset: "assets/models/MIGAN.mlmodelc")
    guard let path = Bundle.main.path(forResource: key, ofType: nil) else { return nil }
    let config = MLModelConfiguration()
    config.computeUnits = .all
    do {
      return try MLModel(contentsOf: URL(fileURLWithPath: path), configuration: config)
    } catch {
      NSLog("MI-GAN eraser failed to load: \(error)")
      return nil
    }
  }()

  // ponytail: one cached erase result (the preview being edited); filter changes reuse it, and a
  // new stroke only erases that stroke on top of the cached image.
  private static var eraseCache: (base: String, strokes: [String], image: CIImage)?
  private static let eraseLock = NSLock()

  /// `up` with the given strokes erased, cached per photo + strokes so only new strokes cost a run.
  static func erased(_ up: CIImage, _ strokesArg: Any?, key: String?) -> CIImage {
    let strokes = Pipeline.EraseStroke.list(strokesArg)
    guard !strokes.isEmpty, let model = eraseModel else { return up }
    let descs = (strokesArg as? [Any] ?? []).map { String(describing: $0) }
    let base = key.map { "\($0)|\(up.extent)" }
    var start = up
    var done = 0
    eraseLock.lock()
    if let base, let hit = eraseCache, hit.base == base, hit.strokes.count <= descs.count,
      Array(descs.prefix(hit.strokes.count)) == hit.strokes
    {
      start = hit.image
      done = hit.strokes.count
    }
    eraseLock.unlock()
    if done == strokes.count { return start }
    let out = Pipeline.erase(start, strokes: Array(strokes[done...]), model: model, context: ciContext)
    if let base {
      eraseLock.lock()
      eraseCache = (base, descs, out)
      eraseLock.unlock()
    }
    return out
  }

  /// Channel arguments as plain Foundation values (FlutterStandardTypedData → Data), nested too.
  static func plain(_ v: Any) -> Any {
    if let d = v as? [String: Any] { return d.mapValues(plain) }
    if let t = v as? FlutterStandardTypedData { return t.data }
    return v
  }

  // Detection per photo (nil = no person), keyed by the editor's mask key. Small: one session.
  private static var masksCache: [String: Pipeline.Masks?] = [:]
  private static let masksLock = NSLock()

  /// The person/skin masks for an upright photo, detected once per `key`.
  static func masks(for up: CIImage, key: String?) -> Pipeline.Masks? {
    // Person segmentation needs iOS 15; older phones get the whole-photo look.
    guard #available(iOS 15, *) else { return nil }
    guard let key = key else { return Pipeline.detect(up, context: ciContext) }
    masksLock.lock()
    if let hit = masksCache[key] {
      masksLock.unlock()
      return hit
    }
    masksLock.unlock()
    let found = Pipeline.detect(up, context: ciContext)
    masksLock.lock()
    if masksCache.count >= 4 { masksCache.removeAll() }
    masksCache[key] = .some(found)
    masksLock.unlock()
    return found
  }

  /// The `CGImagePropertyOrientation` with the same meaning as a `UIImage.Orientation`, for
  /// `CIImage.oriented(_:)` (Apple's sample-code mapping; same-named cases differ in raw value).
  private static func cgOrientation(_ o: UIImage.Orientation) -> CGImagePropertyOrientation {
    switch o {
    case .up: return .up
    case .down: return .down
    case .left: return .left
    case .right: return .right
    case .upMirrored: return .upMirrored
    case .downMirrored: return .downMirrored
    case .leftMirrored: return .leftMirrored
    case .rightMirrored: return .rightMirrored
    @unknown default: return .up
    }
  }

  /// Finds faces and the person in a photo, on device with Vision. Returns a small RGBA mask of the
  /// photo as it appears upright: red = faces (soft ovals), green = person (or, before iOS 15,
  /// a soft area around each face). Nil when there is no face and no person.
  static func subjectMask(_ data: Data, maxSide: CGFloat = 512, accurate: Bool = false) -> [String: Any]? {
    guard let image = UIImage(data: data) else { return nil }
    // Draw upright (applies the orientation tag), small: Vision is fast and the mask is soft anyway.
    // The full-resolution export asks for a bigger, more accurate mask so the subject edge stays clean.
    let s = min(1, maxSide / max(image.size.width, image.size.height))
    let size = CGSize(width: (image.size.width * s).rounded(), height: (image.size.height * s).rounded())
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let upright = UIGraphicsImageRenderer(size: size, format: format).image { _ in
      image.draw(in: CGRect(origin: .zero, size: size))
    }
    guard let cg = upright.cgImage else { return nil }
    let w = cg.width
    let h = cg.height

    let faceRequest = VNDetectFaceRectanglesRequest()
    var requests: [VNRequest] = [faceRequest]
    var personRequest: VNRequest?
    if #available(iOS 15, *) {
      let r = VNGeneratePersonSegmentationRequest()
      r.qualityLevel = accurate ? .accurate : .balanced
      r.outputPixelFormat = kCVPixelFormatType_OneComponent8
      requests.append(r)
      personRequest = r
    }
    try? VNImageRequestHandler(cgImage: cg, orientation: .up).perform(requests)
    let faces = (faceRequest.results ?? []).map { $0.boundingBox }

    var person = [UInt8](repeating: 0, count: w * h)
    var hasPerson = false
    if #available(iOS 15, *),
       let r = personRequest as? VNGeneratePersonSegmentationRequest,
       let buf = r.results?.first?.pixelBuffer {
      CVPixelBufferLockBaseAddress(buf, .readOnly)
      if let base = CVPixelBufferGetBaseAddress(buf)?.assumingMemoryBound(to: UInt8.self) {
        let bw = CVPixelBufferGetWidth(buf)
        let bh = CVPixelBufferGetHeight(buf)
        let stride = CVPixelBufferGetBytesPerRow(buf)
        for y in 0..<h {
          let row = (y * bh / h) * stride
          for x in 0..<w {
            let v = base[row + x * bw / w]
            person[y * w + x] = v
            if v > 127 { hasPerson = true }
          }
        }
      }
      CVPixelBufferUnlockBaseAddress(buf, .readOnly)
    }
    if faces.isEmpty && !hasPerson { return nil }

    var face = [UInt8](repeating: 0, count: w * h)
    softOvals(&face, w, h, faces, grow: 0.8)
    if !hasPerson { softOvals(&person, w, h, faces, grow: 2.6) } // rough subject area

    var rgba = [UInt8](repeating: 255, count: w * h * 4)
    for i in 0..<(w * h) {
      rgba[i * 4] = face[i]
      rgba[i * 4 + 1] = person[i]
      rgba[i * 4 + 2] = 0
    }
    return [
      "width": w, "height": h, "rgba": FlutterStandardTypedData(bytes: Data(rgba)),
      "faces": faces.count, "person": hasPerson,
    ]
  }

  /// Paints a soft white oval over each normalized Vision rect (origin bottom-left, like CoreGraphics).
  private static func softOvals(_ bytes: inout [UInt8], _ w: Int, _ h: Int, _ rects: [CGRect], grow: CGFloat) {
    guard !rects.isEmpty else { return }
    let gray = CGColorSpaceCreateDeviceGray()
    let colors = [CGColor(gray: 1, alpha: 1), CGColor(gray: 1, alpha: 1), CGColor(gray: 1, alpha: 0)] as CFArray
    guard let gradient = CGGradient(colorsSpace: gray, colors: colors, locations: [0, 0.5, 1]) else { return }
    bytes.withUnsafeMutableBytes { p in
      guard let ctx = CGContext(
        data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
        space: gray, bitmapInfo: CGImageAlphaInfo.none.rawValue)
      else { return }
      for r in rects {
        let c = CGPoint(x: r.midX * CGFloat(w), y: r.midY * CGFloat(h))
        let radius = max(r.width * CGFloat(w), r.height * CGFloat(h)) * grow
        ctx.drawRadialGradient(
          gradient, startCenter: c, startRadius: 0, endCenter: c, endRadius: radius, options: [])
      }
    }
  }
}

// MARK: - BEGIN PIPELINE
// The photo pipeline, platform-neutral (CoreImage, Vision, CoreGraphics only): the gallery channel
// calls it, and tool/ricoh_check.sh runs this exact block on macOS against a real photo.

enum Pipeline {
  static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
  // Meitu Ricoh (506004417): compressed 17x17x17 3D LUTs (4391 scene/non-skin + skin)
  static let ricohBaseCubeData: Data? = decodeCube("bdZnUJPr2vD9k14EpAQUQZSioqAuBSlSrEi3gDQBkSK9LnqXJh2ld+k90qsQIgkkQkICYRGSQGJ6skgo6ux35v324tr3vp/9zLyZ/2SOL78cc12Tc64LACACgCIAWqIi+uJiZpISTpKS/pKSiZJSeVLS1ZJSHZJSY5JSixKSOAnJXXGJXQlJ8M/ntAg4LwauSvxf5L2UdI2kVOdvIgn/b6IkcpICRFpbRfy6soSlkpTLaelAOcmUU9KFstK1MlLd0tLjklJwSUn8f4io1u+kdMTP6ysb6596oCvnpq0QonU6U+N02RmFJoh8v4r8pKIcQv7U5inZPSlpqrS0mL6M+FUZMQNxyJ1T1620nKxVfYxVIo3Usm+eKTM803pNbegyZEYHgtJUIWqo0CFK9DPKkiZyUibyUmayp+5Lajkp33PRD/TUSnA4V2Cr+cH2wqfHF4ceXfhyTwttrbljqcEyOcc2Vpd+CjlJ1lnllIucirecYaimR5R5VsrV8mDdhjc6Hb6XPvtc+eJzBe19ZcdTj+2py3TXlQk+KxOiLht8ViEYohB1+lwKxCnPIPa9zcdqo085hoNp18YTDRbir3+Lv0mMu8mMu3GSTJ7G73I1FHO0FPPVlEuUjOt0/JotSjpc2nofjPWbfak1QlYYY4qN/ioyZRaaMopMZaq0ZWt0Zap0TlfqKldeVKqHXO3WdB8wje9xahr2+Dz1eHHScq337kb73d0mC2adBbPJSrbf4KRTfQan+wxVe66fHbisO67hOHsret4ma+plD8x/FvnsG/YxcfE+deIBd+QRb/iBwoyJwoz5ybfSrJnqrLn2jNVFmM6Dleuhq48y0M+rlwLG10JQm+6bJAfmxuO/l2yEK08Ulx+cBFm2Obv85NyyjTbqieGqqTX+duDW45Qt5xK8byc2cnE7krDntct6ekB1ONx1UMU/Vdt4po5/pol7cXHD5dKGq8XWM0uyuQ/1SSz9eSnNp5EUNkZKQtNiaXxf9oHr38KXWhRfbYqfNslPj/xGn/Lmjz1/R0awLdvBl/80Zt+zXBDUxAvvpSd9ZWVucZO4PwK4P4OusGL02TEGzOiTm27CirfhJLgJEl8JQvwPfWOP/YuPI1p/xfYcJo/z32GE+dTjzO+/0vTooVdoYddo4TdpESaMyPvMaBdOrDvfP1Dom3AUUHoU3nQU289P+8J/h93PZv6MZ/yIhwCxk0OmAEQ1RcSviEmaSkg7Scq8kZRNkjyVL3WqWlK2Q1J2VFIGLiGFk5A6+fOzxCUhYmJAROS0iKiWuLi+mKTZP8T//xCZ/yIn50XyhJxVlBRRklCAyFxUlr6uJGOlKPtcQSZATiZZ7lThKdlaWdkuGdkxKel/b9n7h2jqyolfOCV9UVrriorxFYUHusovtVVCNFUy1JVKzyg2Qk73KstPKMgvyZ3alJXdk5FhS0pduHNO8pqigqESxFjOwFLLwfLMqztnI4w0sm9olBuca7lydkhXbfqi6rIm5K8zyjSIEkf5tNpjNSlLVXkLVQVrBU17FWvXa4Ee2n86Xsi31al4ovvpie7gA+25exdQVueJ5hrMO+d4RuqnPSBSrmflXNQVX6qovlK+GqjpEWmZkWhQGnC59s2VDt+rn30Nvrw2QPtc3fG6wnTT+9tNVyFSXSbsvFzoeZVQLeUIVc0kNaecmxF5dh8q7rRm3+xLuT6WeONL/O1vCUbEuNvM+Jv82BuK+boy+bqn8vWU8y6fzb+sVnz2Tq3e62bL3BbXT72PR7osZqvNEGUmmGIzYpE5o/gur8hcqfaqTK2+TO0V5WqDs9XX1eu1r3ZoufWb/tnztG7IGzppD5t8sNJvvdFhTW6wYtRZ8xruKfcZyffdluu7dTKo9d7R6TPTG73oMHM7ZsE2a8q9ez5wbtnt25rdXwuPqROPOdBHf0OfqE5bn562UpyxUp2+pz59X3vmweUFw4fLt8NXbdPQz6oQgWPosBX8q42dp4x1+7+X7A4WHc4i7ZSRNqpIu3MIB02Eg+6ygxHqvjX+jv/mk5St5yW41x2YqMWtGMKuzx7zhXDv6THBWQv38ty6mybupdb6S91196t4jwfbXvfI1q/3HGKprmU0v7qTI7aTgqEm7XICWEKPY47bFUqgDiVAlxxwmRJkSH5rvPvWkRHqRHfx4T2P4XmV7gc38SK76Elw5jsCN4X3I5j3y8+YlXCNHWfIijsZ7nIS7Dgp7oLU1/vh/gd+sceBxcdRLb8Seg9Tx/m5OGHR3mEW7/+NMqJFX6VGGFIjblNjzGmxj5nxLznxr7jBgUK/hIPAssOo5oOEfl76HD8Xy3/H/JHI/lekuDxETF5FXl5ZXVHZAHLGCgJ5AVENVFFNVlJ9rwSpVVDpVlAek1NcPHUaJyu/Jy1PlZYXEVMBACIPlDVElPVFlc3EVJwlVN5IKidIquRJKldJKnVKKo5IKMAk5LES8rvicrsSchIQVVGIqqIK5KIS5LoixEIB8lxBJVBeJUkO8l5WpVZGqVNKcUTy9KKEPO43kT8hktpKUroqKrpqWpfPGump39c+56Z1NlRDLe0MpFgVUg9R6VVRnlBSWlJU3JCX3z0lRz0lJ3PzrNxNdZUb59SNzly30LMzu+hprB1+Syfb8EKZ/vmWS+cGdNSnzqsh1SEEVWWqsiJdWVHO+ryCtZbKvQvq9y5ctNW49/wP/xf6fzro59rqf3ii3/748tADvVlrHbTFBaL5+e/GGiwjDXl3HTk3HSU3nbNuOppe5w0CdLzC7qdHGZUEXK/1u97hewPqe/OLz3X0K4Mdr6vMl5fZrpfkIy/Lh+srh11Ti7h2IcLwQvx5pyzj6Fynj0UWLZkmvUlGowl3vsSbfEsw+SvOmBlnxIozUsi/rpB/Qyn/1pl8o/P5RjqFBuZV1/ybHuQ3ebV2O3xuuz9TZbVUarVWbPVXsTXzpCIrhSqj01V3lKqNz1Sbalab6ddZ3GzX9+i1Suxyre1/MzT+9MuIzUrXI1zrQ1LTA0b9Q2b9Q6UeS8UeS5Ueq7O91pq99/T67+sPX3WcMoudd8ie9OqZC5lFeK2tOG3N2O+N2rKH7blQO8j0I5XpR2embM9N2WlN2utN2/8xb/kIaRaKcshEv/wIfzu6Er2M8yMSXRkYZ/6S099wpzNw57PwpxqLz7TgL3ThrpeXnluuOD9YtwzEO6ZsupWvB7atxS5uJmxS/Ml0DwH5hXDH5Tz2lRb21cV1bx2s91Ws3x84PztCwGOinf/u84TdVxX0gMadaOh26upe2i47mLnv/Tf3lR4pWI8UcokUYkAK+4Mcbr0b9ZQe5c5448dxj+P7lfLDW7ixfbS0eXruX5wszmEE9zDckJNsyE76g516h536kJXxlJPlvZ8Vwk8NEYYmHYaVHMW1/kjtP8ga5xVghSV7hzmMn1k3GEk3mcl3GClWjNQn9PRnzExfdlY4Lz1aEJ0ujCk9TGwRZI4c5nwR5KH5ed8Pc3YPMtVVdEUV9ZQU9TQVdQ0gepYQ3acQHX/lC0lKWvmKGjWnNTrl1UflzizKqeJkIRQZZaa0IgRcAuCqPNBXB5euAG0TEW1HsYs+4lpxEuezJDQqJTU+SZyFip9ZEFfFiENIYsoMMaVzypfF1K4pKl87L3/FUF7P4pTO01M6/rJaCdKaOVIaVZLnPkmonxDYf5Hzl65KGVxX1b+mc/nqH7r69y9efnleL0RDN0Vdu+jMhTrI+S4VjTEldbjCWaycKlkawpRU0jK7JnPnkuqdK7omhjfMDGxMr3sYXQu/oZ99Ta/8ik6T3sVeHa0pbU2ElsaGxtm9c2fZamqaNldPP9I/8+ia9uM/DGxuPXhm6vfUKNbBKMfu1ocnN1ofGAxZX5m1uLRirrNlfOH7LU2u4Tktz9sq7jfOud/WdjfW9zS58drQ8+2TlFDLIn+z6temHX6mUJ87X3yNUV63iC8NmC76/OdXzkeYq4abnAs3vRBhrhdh8Ue0qV26RXiWa0Xeo6a0e90JliMJVnPx1t/irYmxlowYc36M6fk8a9VcK40c64t59y/lP7xZ+NCy/I5/nV127euWDrehOrvJ8sewksffih//VWTDKLblFdloVj1S/Xj/XOXDC5U2ulU2hrVPTJtN3DsfJXV7Vve+HRhxmx1wQrY7YJrtifUOjHoHboPz+S77M122Gl32F7ocdLscDXodLYYeOY/dj5t2yZ707ZyOmll8jYK/3Jx6vjvizBp4yh94oT3uem7s+fnxFzrjLy+NvTSccLOZ9bBbfBSCfJGFelW1GDG2nLSMCdokvKItu/IWXQQLL3UXvbRgntoLnnoL3gaw18bwN3ZIPzuUfRDWNQXv+3E9rBOdDMOn4Yih32m+/G3PQ4zHVWyQLjZIDxt0DRN8AxNssR7mRAhz3fIJoHgmUwIqqRHNxITP29locjaFFcnl+x8x39wmxV8hxxmQE/4gJVjsJNqTU9z30gKpSW8ZgQmckDJObDs3pY+eBaMWbXHy2Acx3OOwe6x3xuxsE3bWyWDHzHFj5/nzChL5pbGC5PSDxLKjtNajd0OHeeO84rX9j9SDIu7/k/qImWPGzLZmvrNh5DrTcz0YBW85RQncolRedo4g44Mw65OgYERQtCAoQvOLvwuKOMJsCTULcVULRRXz8womhrJ37sr84XzK0E/22p/SV7Kl9T5I6rZKag+JX5gT1/ompkEW0yCJaYiIWYuIWisAy3PA7AowMQO3HUWue4tdixbXTxe/Ui6u1yKuOyiuMyeugxbTJoud3xE7L6VuLXnO+rSK1XkFCwNZM0tpY2fZP/xkDOKkrmVKXqkQv9wqrjv0m2iviWmdEJKYlpzh/VMG1qqG1tpXrG5qWd7TMHuhcTvo7B/JqoYFKtdqlK91Kl4bkdeHnbqEkdIlSWqTJbWlH9pIPXiseu/hJev7dyysbEwsPI3MIm7cyTIwLr9q1HTldt+lWxMXryO0DDbOGeypXqOqXZN1MJe1Nztjb65nb3nb3vqh073XjveiHaxzbS2rHpp+sjYetLo9bX5z2ew64Y4h7bYBzcjgtLeZqreFprflJZ/7N70f3fe18XrrnBT0pNDfpsrvUcfrx599H856WKLdzYkvTRnPjJjORqpR99SjH2pFPb4cZXczyt4yysEp5Ul0hk95tnNjqn13gv1oouOXBEdUnP1OrC0z+hEr6sGZfDuNfHvtfMfLBc5/5D83z3exKbV9U/0ivya4udVzsOr5VNmzhaKn30pe/FXs8r3YhVHscq7KSbPK+WLVs8tVLjcqX5pXudvXP/dqd07rflPdFd0P9ZnpdFtqccU0uP5V/5LR4MFo8tTseXm++6V2l9ulLk/DLm/Tbm/n/tcuI05/TvoWTAZ3TiZPzb9FLfhsjHlRhryY/V6sgVdakz4XJ/10x/2uTPjfGA+4OxHgNPP2xbxrNMI3fzm4Ch77eSkDuRZJWH+zB/PmzPlw5310lt7qwoMvwUOuLoYYwcPvwyOeI6N9VoJCMH7p629rcDEd6EwY9h1+O4ZKCuSv+/M3/C+tR19ej76KjbuJjTfDJNitJbnjU0I2UoO33qaSwmvISR07GcObBd9IBRRGPJ8TzKGH3qCkn2RETjcnZ9mQsl/u5L7ZzYvdK4yhJ2QyEytYaV2cd0P0ogXqx01GEUuQzBGmmXEKzNgFVqzCJ6xiV2aZH7MsnP0xg1eTt1+eL8itFOZ/Oiz+LCyZ5Fd+49bt7ld8Pyq14BZZcIsfc0oc2aXurHJ/dkUkpyqLX18gqHwvKKg8eN95WDZyUDa9X43mNewKKqmH5ecU7SXPPlNQdtZUsL8q8+SupI2z1H0fqbvRkmZpkmZlkneaxY36xYxmxG6hxG7siF6nihqqAmcRMddT4PlZ4HQJ2JuAJw7ggRewihSzTBEzLxEzbRQz7RW7My1msiJmtCV6c0/0lrrSM0kNN3mIq+bpZ/pSjuYSdo4SD30lraMlLVMl7paKm5+Qvt/kDkrMaFv01gk5f/m5zG03tZsvtfVfXr/wzFrV8QXE1h/y8E/l+++UrCtPW7XIWQzJmM9KGqPFjYmit2hit3XvuZ1+7KV5303/4cs7Vq6PjJ6533AINniSpv+k8NKjOu0H3Vr3RjWsls5YYSF3KYrmNAUzHXdPGW9fNQ/vyx6vzF3cnJ65+Dg8i7Z1yrFx/PDQofWebZ/lk2mLJ8i7Nhsmj3ZvP2DfuK/r/0w+wPlsgLPeG6c7b57avXH1DnRPDHTP93Oteu3a4f0M6uE45+6w8uIJwekBzfEB1/He5fgXZ+KdL8Y9vRr3wjTOzS7O2y3RIyYtqCTtVV2iZ1fiq88JXvPxHuhYt63I54wIZ36Yk8F7L83Cl7qF7teKPO+897V97+9eFBBQ7pNbGdPcENhX/nqs2BdW5PetJIBYEvC9yI9X6HO1xvdi7SudGu9rtW9Mq08OfJBbbbBPg29WZ3hFe9LgQPB0awC8yX+1IZDY8PZ7fTC3IdiwN1CnL0CvN8CwN9i0N9S2J8K9L+rNYFD8aHDxeGzbWNbkbDRyLAQHDdoZCP7eH8YbiLwxGak3GXZ5KvzGVKTZZIzdRJzHZELwdFzUQkguPK5uMX10Mf/rShJhNXJ3PpQ1FcafiTRGJF5BxhsiEm4jkqyXkp1haa/hmZHIrBh0VPZaQj0mvQtVML9Wuk5I2SPEcFcjBahoi/Wsm7jM27gM8/WsJ9gc97X8AMz7PzeLUwnZ77bTq4nZPcT3Y5sf0dsVZGo6j5Eg3Iq3JRWaUgosKPlPyEUvdor9SOVh5PJkStV7amUhPb+WVdzJLP1MrZgj1xHo1Ux+loCX+oJZacP+aM+qfMms8mFUh9LrEpgNuayWD7z2cn5VnaCyW1AzIWyY4zei2G20/Xr2j/cvWdV2rI+OrCp3VvVrZm0YoyGJ3VzA7azl9Zbza+oFNV3C2omDpll+E4rTQRU0cX6UiChGiJwOl5N/qyETcFXmjZm0l6OUh6+Ua4zMs3RZ51JZx3pZ+15Z+0kZ22XpR9vSj/6SfiwiHiUiFiUrEnEWhOgB/zvAxwF4eQP3aPAiGTgXizrViTp0iTqMiTogRR02RewIonZi6tEiZ6JlIZGap8P1pQNMJfycRH18gWe0qGuq2LNiUec6Ucfuf8iyqAPhhIjYyZnEyBrFqN2OvqAfdf1CmCXE/7n8mwA5nz/lPDJOuZXLvWiSftYn6Twl7rwi6rAlYrstYqdoF3vaNkbDLuba42hji8hHt0Pc9AOC9V6n6Pnk6r76oPXyk8ZLqJrLnNILtLwzUdqJKOOg5pOs6p188VX8TY9oK49oh+eRr2yCIh8GZFr7lVj6Ntz17jX2HLvlATd0w152Ieu6ULSfKySkySeknY1LNohJsoqMex4WE/A2Iu5NcIFPYJV3QNurAKh7wOzLN0gXn81nPlRHb5qD9+l3kQpZ0WczI6+khZmmhjolhwYmRsalRBcnR9YmRXbGh43Ghn6JCkSH+/8V6kcL9v0e5KtaHqxe+la3LPR6SZhFSbhzSVRAUUJkSUx+WWrTx/jeoujx4tj5kjh0ccxOYTQjP5xZEK7VEK7dEK5XH3azLtKqLvZZXUJgTXJcfdq7lpSPzTkDbYkT9fGL9QmrDcnbDSnMhhRGU7LuQOzlwbir/XG3+xLu9yW59qYG9WTF9GanDqWUjWR+ghZPTmUgoCnY/iTSQBpz8B1rMFt/Ou3aTMbN6Syz6czHU1mekzkh4/lJk++zZvNKYLktsKKxhY9w5Dv8Qjp5OoU1lcGeyriJyPsDmWuCzLuHyHNcyvNdLIpYLE1FVhStVJai3jevlvWhP8LQNRhcPnUti7OSwVnONFsvNl8vubdebIctccOU+2M/xmKq3uEaP260VBA+Nux87CfWjG80orcaSLsF3J13/J2ch+TKx+SPDqRKV1K1L6k2fKchdae5iNRZv9dbTW1qotf3MZqnmC3w3e6tvZbvnFIOq/wpq+EFq8Gd1ejLbA5mtsbSW3MY3eWswWbOcAu//xOvvXe/bVrQjeD1fWMPUnntNEHbc2bjC2bjyRuAH6MphN6SQGvPp/VUMAZbWKOf2APt3M4+Xsc0vwfJGdjkdH/nt1K5zWry6SKK2TIKWRpyaZdlk0xl4uylIr2lQqMlg1Il/Uuk/OqkXndJ+4xJvVqSfIWX9CRJekJEMkXEc6VEc86ATD2QYgwSbECMJ4iMAKEpIKgI+NcAvw6R16MivnARX5yI9w7wUT2dJaKWJ6maq6GUfUU2zVQiyRbEeoHoqN/kbTEIOCGdv8lruMjrfxMtg3dypgUqRvla+rk3dLMs1VKd5BNeS8fFSUZmSIaVSQY3SAZ0ifuPi/otifhuiHhTRHx1HucpOL0/51BgYJt/yzL3kXGmq36y/4WEJI3YnHNRlRrhzWfe9qkETckHLEu/IYi9poj5Gnrnq/m81/EtuPGm4L53gf3zHM8n6SGWyRnm8YWmsbV3ojtvhUMNQr/ohXzTeks6G0BTeXMzrkQ98aN2UsWd+JJH0e9do/L8Q3KivdNzPJLLPJKaXOL7n8ZOOkYvPYnAPQqjWIeyLIIvF5crlFefLa00KC63Lix1yX0fkpWXmpFblJxdm5TZFZf+OTplLiIZFZ5ECI6nBsVxgmL1avOVGorONLy/XJdvWp3jVJEVWJqRUpJbXFnUXPG+/2PRePl7WFkBpihnJz+dnpvKy0nVb80+05Gt3Z5l2Jpt1Zzp0pD1tj4nvaGosKWovu3jQGvhZGsJvKUM21JKai1lNhfyGvJNBnMvD+UYDOUYD+Y8Gsjx6M+P6CvK7Kv4AK2vGinvGWmYmShHDJVioOU7w1WMkWrecNW9maKbc4XGs4XWM8WO0yW+UyVxkx9zpuqq51prYbVdsIax+fblpYqN+QrybAVzroY3V2uHrDBfrrBGVtghProjKoOWqhIXawoXW2qQnQ2ots7V5pG19kV09+Z67S7qI2u5io+qfYGre4yrscPVuqzX+WBrI7FN6ZiWcmxPI37w00Z/x1Y7dLtrltCHIfRSKHXsjcq/8bU+pJYX5FZ3cqs3qSVopyWe2J5L7K0kDbWQRnqoY53UPiitb4E+tEwZ3aEOMdlNf1Mb3jK6vJntfoy2kyGa3p3J7C9lDNczx7vY04OcuT7uKJQ7NMsbQe+P4zjT37kjvKP2YHq3N6PTn9F9MsTSe7JpA6W04Ub6RA9zdog1388e+cwZnuOOrnAm/+KOMbhQLrtX+mK11MVq+QtVmhofr54tNVcpdJTPfSWVGSmRniqRXCKeUC8e1yUWMyoatSgSgQUROBAhIlF7kph4jSqo1AVlxqDoCchzA9khIDMRpBeBlFoQ3wnioCBmAcRgQMw6OHmE1Z0kplp7TqnqyqmPJpLFtiDfA7wL/k0y/kPiR0DsCcGCqBNy2qxOwaxO0bRO81qtoV6VpXqZk0KRt3RehMS7VPHMMrG0erGkbrH4URAL+70iCgeilZ42nn7acNa5Xt++7g/r2oemH12vlQScL0hQy8uG5HyAZLSopPfKp0xIJSLE4nEgFi8afca/UTWgUSuw8XpAw33fOjuXGi/bimCLohSjgoJb+TU33nVcyxy8nD51MWXlbDJBIXFLIUEzuV0juf1SYotZQqNtUoNbbN2bkJpon/Ks50UlTwsbnfJ7HHJHbLK/WGd8M00j30wh30i7WN5zvrznUmmXWWmHfWHLq4LGiLy61Iza/KiyivCS1vDCgbcFU/55yNe5OM9silvWrmsmpKtfqatfvbvfsKP7fmunS0tbWENTZm1DTV1La3Vzf0X9ZFkdvKRmtaSGVFjNzP94EgTapTzcrTbUeXWg9W5vk3NXQ1B7TVpLdU17c1tX+1BX20xnG7K9Zb21kdxcz2yqZTXUqE3Wn5uo0xuruzlSe3+4xm2oKnygMmewvmG4q3W0c3C858tYx/JoJ3a0izTazRrtYo10GC7UGs7XGC/U3purdZqtfTNbFz9dVzLT2TTb3wUb7FvsmVocWoF3b8x3UuZ7WLA+FqzfAtVohWp8sNLktNL4arkpDNGYiWj/gOw/+el+9ETf6uAkZgixOraJ7d1Dd7FRPRxUrx2+w2Gj48VGuxeuJWi9Iwbb/h7bV7s+3IWfgm7ODW6NT2yPwrcmcFtTVGI/e6Obs9njTu7xIHf5krqDyL3RpJ4s0sAH0mgTebKfPA8lL4xTFyepEzD61Le9OTJ1lssc4tCGglj9QayBMNZADHMwgwEtZozXMWc6mQtDzK/jrOVpzvIkd36BN4vhL2xy4CzuPHt/LoQ9HMqBRrKHUtijOezxUsZUPXO2hwn/zEJMslFzHNQMF7bIX/gmWPiLt0jlIL7zFxS1mqW0W2Uutp7TbNZXb7gLqXOU/+glVRwu/j5Z7H2JWG696Lsu0axRkLYAUjEgGQdSpCVaRCTbRSTaVEVadECDMai1AZXuoDQIFCaCwkKQVwty2kHWZ5D+BWSugTQcSJeBtIqod4iotZ+FtF2WazKRrLcF1Sck5DcpKgT5J6TjN8lcAOlrIP2EqBm1K9ztVDDr0DBoN7jUaqnR6HS6xlu6IkyiNEmspFS0oE6koEskdwRkwkA65p8t6g6dis+6VZ92XXHovHGv/aFZi6tBvf+F6khIebpiebl8UZP8+17p/HGJnEXRbCxI3wBp2v5dykE9F4J6bgR23ffrtHVp87JvCrasTbpdmWtYUX2t7NPl4gHdwmnNfITKuw2pzC3pLMPEHs3kfsOkHrPkniep3R6Jnf6hbdG+jZnPagsdqxvsKntsyj/fL5m9W4i6VfDXpbwdvdwb5cMXPk4Ylg1bFQ84F/W+KeyKKuxMzWzPjW4oDa5tCaweCKga9y2Hu5dgnhZSHN5T7Av/aBu50DFm2D5i3Q593jro19L/Z0PP+4aeuub+hvLO3pL20YLmudxGdFb9Vnrt9+QqRnKV7viE8vj0xfGJP0bHHgxD3QcHI3v73vX01vX0d/cOQbv6p9t7kG096y09pKYuVlMXu6FTe2YIsjCiNQc1nBmwmupxGe8OGWnLgrbVjfT2jkE/T0K/jA0tTwzjxqGUkQH2SD9nuN94sfMKvOcGvNsc1mU/3+Ez2xo701o8290yDx1cmBhaHJ1dmkQtDm8ujlBgY6zFMc7imA2qwxzdaY3ucEC1eyx3hSI70hGdH5eHulCTA6jpMfTsLGYKuTpLWBvdRQ+z0WPc1XE3fK8Dvucpvscb3/MW1xO/3le0Dq3Hjffj50c2FicJi1NbMwjiwsYWjLo1ztkc4RLGAskDr8gDr8kDweShONJQNmm4ijTdTpofIn+dpCwv7K7O7sHhNBiGCt+lwrnUSR51+k/WeChrJJI5msgczWaMlzNmGxkLfUzEOBM1xUQvsrELHBSCh8BykX9xUSweksOHJ7InIthjMezxVPbUe/bsB9Z8CxPez14eZ6FnWGtwNm6Ri0bwkGs8JImP+s5ZY/GRmhr9UtpQqYtDZzUGL6v3m0G6HU+3e0k1h4nVJ4pWF4KqOlDWAco+g9IFUPQNvN8BBapigyIywyLSUBXxQW0wYAR6noAOd9ASAhoSQE0BqKkBFe2gfAiUfQElaFBCBO/PqgyJnBsWOQtVUxu6pDBoIt1nJ9r1D2n8E9SdkFpQdUKgoPR/ifZNqILFiMLd4TMGwwZXhywuDDoqdvvIdISLNyeJNBSCujpQ2QWqoKBiARR/AyU7oEjPdljx+Sjk+ehlxxHD+8P37w653uzz1+6KhLSkyjWVSDc2Stb1StSMiVUvilSsgeITcj1wVDlk/GLw+I2gUWv/kSeuUC+ngeB7PYlGbdn6LRW6zc0X6wc0ayfVa5fkP+LEyiig8G7qmH7axI2McfPMcbuMMY+kkTfh0Gj/gYzn3QV27bUPWjqsm6CWjTN3alEG1ZualdTTZY/KpwzL50zLZmxKJl6WjvtXjMWUjKRmD+fH9ZW87W543dbr3Tbu0bzwohFtX0u8V826U2XTOX+jC27etWjbteDRMRvaNpnaNFbeOVXXPNn4caztXf9QZvdMWicioW09omn3bT3Hv852aP4mdNESCrMbnPcYmgsdmE4bmPwwMP0JOtM7MNvfMjbZMAKrhaI/9v9V1ve9qOfv3E7zebj2ItJwEWExD3ecg72emo2bmi6YnG6emumfmh2fXpibmFsencaPTlNGpljQiUPohPHKzIW1xSvoWWPUzCPklPvSWMTCSM78cBNssn9xZnJp8QtiAQ2HbS7BduEw9uLCAWzu0erwTeyEMWb83tro09XRQNRI0vJQ+cpYN3oWiobNrCJga4hvGOTWGoyKgbPX4AdrcLfN0YdbYw5b4y6bo2/ww7E4aOH6eD1+emBzcWwT+YWAXthCoojLG1soKgHOIcAPCF9DyOOvdideUyaCKRN/ksdzSJOVlLlOCnyEgprZXVvcXV/eW0fRVjeoq1TaKpeGOKTAU1gzkeyZGNbUyZDLPHmvXWhhIgdOzhdr/QsLh2QR1lhbKO46no8lc/Ec3vohF5nBgcVw5hI4CxmchfcceCUb0cFGDbFWp9knBL/C3sKwt7/x8Bu8dQoXz+QShPtr0mozIudmRdRnVdVm9BSnTKQn7MSGvcBgCOhNAF15oL0atHaAps+g8Qto+AbqMaBBSnZeRA4mcmpBWWpeW3TmNpiyBWOeYDgY9CeA3nzQVQk620EbFLTNgeZvoGkNNEurz4towkQ0YKrqC3rKsyay03ZiY16/yUAi6MsD3VWg679IGwY0q5osKFguKljAVG/CrhnMW2rPOKlM+MqMRogPJoH+AtBTBbo7QPtn0DoHWtZAGxa0nHsKU3aBK7suXnq2aPgA9tB67sWtmQDdsRhVaMqpgSKJvjqx3i7R7lGRzsXfK9rWQaveWzgk7KtO6Nc/QuD3AhZt3Ba8nGeDH0wmGo28uzZUer6/Qb23V7V7QqV7SbodJ9K2IdZsnP316jvE7RyE9TuEY9ZXr9RF/whYdMBMptt4gcNIlfVgi+nA0J2+mRs9y5c6N9S7tiDtT8oRlhWIxx8RzlUI9xrE28qv8eWLaTmwgoTpkpCJeu/hTpfB4WeDcw593x71bpl2E293OvesPujG2HetunWuBLYj/uxE5PYgP3St1LYgmisXP2VP9sUOT0RD4eGD2MB+sncv2bP7+ej641Gc0wjWHboWOIROHFwuHELWjaG7xla7B1b6WxaHy6a+lEyuFI1v5ozspQxSkwZfzGGfzKw7z667z2DezqwlTqPfT6PrZ9C9c6uf59em5tamh74uDS5i+heI3XPM9hlW58yDlfU7GLwVGme/uu6OxoSsrGUgUNVLqO7ltZGVtbll7BISg0asbi6i9uAozhKKC1u22MAaEnB3NnH3NrDOOJQ/diVxDVm8imhdWx7ErEyvoREYDAaL/QuLoWKx3HUsF4t5uPPVhIS0JiFsiXD3rcWQzYV0/Fz1BqxvAzlGQMO21r9tE7Dbm0QinrqF5W6t87bWPakwZyrMjbrotwuLoMDSyfMfKPBOyvJnyur07vrSHmFtd3tjb2eTukGjbfD2sHwaLpr9NYQNj2LDE1nwd0z4ByayhYkaYGGn2RswNmGFs4Pn7G6xTyJSeTtc7jaXQ4hjI8I4iCgOIpmNyGUiKljIT2z04G+yucjZWuGQ8BzKFmdvi0vc45E4vG0ud+uM2orI+VURDbTSOZQeBHXnFMJOAu4J5kPAdBKYKADDlQD6CUCHQN8X0P8N9BFBn6osWkQJI6KIUZJb05ZEG4GVJwDhCRbDwFwimH4Pxj+A0U9gBAoG58AAGgxtA+jZs2iRCxgRLYyyxpoeBG0iv2IngfAA8P+QiX+TITA8B4a+gUEi6Nc2WlOwxihYYSC31/Svr1nooZzOLPucgkeILySD2RNSCcZawSgUQP8hQztgQM8Bo+KOVXHD6j3HGDxce3Bv1dV4JeAKIkYNlnZqvlB8shqMt4Lxz2AYBobWAPSE3AjBqEVidcOxf4Ri773F2HiseT5bDbFZSTT5mm2wUKYxU68w2S4zMSY1ApcYwYBhEoDef7d+Iw9nkrd+L3fd8R3WMx37OnItJgid6YEscIJXW8233JzuNZia0h9BXhjDQ0b3xIZdatdtavH2dbhn9Tjvelxo9Xp8BTYtD1OYgi6LQNT5wD45zQzYTs8+mlyxGicYjX3XHvHvwbt0b3j2bPh34yP78Il9uMJ+fHXfRl0LvrUG25G73B25MPp2FhYws+Y7RXw5wbQdfzu84T667QUlBEI34qD47FF82eRm0yShZ5zQO0QY6FgfKkFOvoN9zYDhU+bJMdNs/4nguW2PeZLP3M7bOWLc3Na7mY2q2c1Pi1vQpe0J+M7k3Pb0MG6hC73atrLVukyr+8ovnQ9BEt2XSd7LpODlnTgkMRu5VYXc/rSy/RlNnFwlwlZJSBRpeWEDN7tOnsEyJ1aF4+iAtW23VaLnGtEPux2F2UrDEMoxhNb17c844tT6ziKehMKTcDjSFmabitniYLYOMdvPdkmW1L1H1F3nXZIneSd8ZyuDuPlxe6OHSPi8vTW3RVjZJuK3STtEMm2bxCGSDolkDzrWhrVhz9x4ycAF0LFxVMx7KrZxDze4h5/cI8D3djBU8hZtj0ylfqdSeFTyEZUcxV715WACOJgw9moyC13IwtSz1/vZm1Ns4gJ7Z5lDwXOoRDZtj8Ogcfe4XOoRmxLNwfhysUFcXBQXm8rBFHKwjRx8D2djknNCSCjO3gaHtsNh/CY8Ko9HPeTsnr5EEL+6Ja2/dUZvU19rw+QM3lEF63MaEyGHSpZZKZZAVIvA2sHCIJhfADNrYAoLZiSVtgGECFS2TyttX5Qh3BLbfAzwnmA9HKz+CdBFYLkKIJoBfAAsfgGz38A8BsxLaW0DHSLQJipqbeupbxuf3rSX2ngF1iP+h6z8F5n7BuawYF7VclvhHvEkFSOi/q1tiytbTzU2feVwUeLYZLBWBFDVANECvg4C+BxYPNmyDhY0XYgQ952T9F4QDW2IDx5uu5huBlzFJ6ivp8utFYuhawDy3+QLmF8DsBNyOXTnXAxJL3LndtjOvWCijRfRy3Ur1G4jxRz37jq2TGO1Xmq5QwwBFUEsAhgWLOAAzOLdjvF7klkB6WEeyfkdySuD+CZ6Ozp4K9Nr4/1TfLU1psUA1XN+eewcEqEG31CAEWQXnzWT7JrJzi1kt2bS6wZSaA0psYKYUUAsSt8uj96of73e7rDaZ7U8ab68bPx10/DrX5fgQQPk1/1k/wFyyCA5doicOUguGaJU91Nq2yif6skdeZvdUdih1+hZ9xWU6/JfjkiSAyJ6lBI0QgkbocSNUdInKEXTuzXTe59mqN3je73Q3cFO0ueyjfHkVVg0GhOO3glCkf2XY+aoIbPUyNm95NndnDlyBWyvEUHtQ9LGlulTCPrUHHVmmDTXTliuwRMq16klWFoR5s8VetgyM2aFkYyk5SCpH5DU1hXqIIY2iaHPYRmIdSZyhb68QPk2sU0c3fo+RGAObv65zgzDMWNwzKR1Rs46/QOO0YqjD+Dp05uML5sMJIGJJbDweMYGikJBkllLRM7STtQ2/e02I4JI/3OblrVNKyPSmnfofSTGJIm+QGYsk5lYMpNAZpF3mDQCjUvY4xOonmz2Uzb3JYflx2KFMulJDFoxndrIoA7S9ybotEU67RuNRqTSd2ksJo3FpzH/prN89/dcBHue+7uBfFIUj5zJJX3gkts55FH27iybusyhbXAYOxwWjcNlcjh8Dnufy07g7kZwd2M4lBTObgF7t4q9187e+8yhznIYixzGNw6LwOGQOVwal8ficLm/FUfj6p7kdZqUIU31KvWK7p6Jxq6jKsVLkRwtT0yR2SqW2KwBuFaAHQSYObC2BlA7AA1RoQN1BjjDkFOjXzxNvyVFswG7boASCkiJgFgICFWA0ApwfWB9BqyvgbUdsKaqQweXGUCPIa9L19Oi34HQ7GT3PMV2/02KwNY/BD8AcP9LLlgw5B8x5B8ylEwYl43pFtfpTheprxV3IyUpSYD0/0t0nzMg3kzVVww9V4aBPePeY7rLXVrAjd2E85QMBXKJGLEWENrB5iDAzf2HGIYzNGOYl6KYRpGMe8EMGx/GKw96qAM1zWo35xalQpNUJ7nVAQhDvwkeC7AkgH1cwDQpZloWMm0KmM/ymF6ZDP84RmwYPdt3t8iVUnOf0mpA7DlDGJHaXJTYXBfB7QKcZwvzWTvLpY15MgQ0M8PrmXEVjIxCZkkWvTx2ryGA0u68M3B3e+IqAaFH2LxIoKrhIqDMwGFW8AgrcoSVMMx6B2WVQNmV/ey6dnZ7E6urhN4dQ/rsR5xy2lq23dp6iP9usZE2zYqdYv05xToZ8mfYZbOc+llu+yy3c5TTN8wd6maOVNEm0smzb7e/vdki+mwyXm4VwNlp86zsBVbBIrsCyalf4Xau8KAo/sQKb2KJNzXPnZtgf+mkfy0jrxeQKO922KnbxShO1jInf5lTssKuRnGaV7k967wxHH8Ovw/H7yPX95dRfNQi59sYjdC3R+ve5bVRSvD8TNx+Po5fgt+v3eB/wvMG8LyJLf7c9j6CKPi2I8ATBRv4/U00ZwdGZ8zRBXO0UpIgmygo2BGUkQR1ZMEn0v4AeX+CvA+j7CMp+2t7+5t7AjJVuEsS7OLZbAzrAMMsou6n7wmy9/ZPhirqfittv4+2P84QwBgCBEOwxhASGAISU0BlCpl04ckT5pDKi90XvBUehu0fxPEF6XxBEZ9fz+f38HkTfP4Ml4/k8nFcHonL/87dZ3OFfK7wkHeQwefG8PgJfH4Gn1/I41XxuB083mcud5bHR3D533g8An+fwhcwuAcszgGPJTxgCVVMOKfu/g5ixNEz4JjpsR01WD7KrEgpZrIooxDQ6sBeB6AMAdI8IKMAeR3sSKnzgObv5DR42mq82/IcG3GOO2CHAVYyYBUCRh1gdAAaFOzNAioaUNfBrqw+Dxj8Tv4K75Iez0SDay/P8Zb8P6T2/yY4sKv+mKdoz1O040Hu8vTNeJZG3KeXOH5n2FFS7BTR/yHtgA4FtP8lmp48iC9P3Zd3xZ1n6Mh7YMd7ac0NMuIk6LLTIaxSceb/krn/EINI3sV4nn4s704U714Yz/Y1z9uLG+bMTXvAzjNhV2qz6qWYnYA+9M+WVUDHAer9Ap55Ee9eEe/Je97zfJ5XNi8gnhcXyc325xZ7sGsfsT/dYPZAmKOitAVAxwD6BqB6tPJetPLcWnmvWniBLbzIBl5cBS+jiF+Sw6tI4DS+ZXe9YA9ZMqd0GTAl+ro8jSBLix7hhY7yI0d5cSO8lBFeDpRfNrxf2bdf377f2brfXc7rT2WPBLBmHZmIu4xNUwbxDj1rlpc8y0+f5efM8Yvn+JWz+03z++2zgo5RQd+IYKRfMNbAn8zjfAlloTyYBBcG6QW9HMkvRPBLkfwPK/v1qP1PKEEvSjCKFk6uCCcQwukF4ZcpAayPj6zmYDJYO0lMSiKrbnW/Es2vWd1vwgg+Yfd78ILRDeH0hhC2cbCEP0CsHyyvHqCXhGuT+4Qe7l4Ll9bKbdgU1G4KGwnC1k1hF0EwSBBM7gjndg4QpAM0+RBHOsRvH25uHG6tHZBggu9TfMYMv4l8WEc+aiQdtpOPusmHUPLBFPkAtnuA3DtAUw/xtEMi/YhCO9ojH+1tHjDXhByMoJF+XM04rmMcf2IedzGPh5jHk8yjBeYxknmEZh7iWYc77KM99hGDc8xhHnN3DwR7h7Xsww/c4xrOUQPnqINz1M89nOAefeEeIXlHaO4Rnne0wz+m8o4Y/GMu71hwEvc4R3CUKjjK2j/K5x9W7B827x/27h+O8g9m9w+W+Aff9g+29g93BYcswRFPeCwU/jgQ/jhvIpSz/p2qmfDSLeFdA4GTtsD7zH603H6a+H4x4NcBfifgjQDuAuCuAy4JcNQuCoGeEOgK5XWE2ppCI4jwiYzAXVQQBgTJQFAEBHVA0AkEo2AfBvgYwCMB/rnrQjGj3ykYCvUMhKY6QgdVwSsZQbjI/5D6/yJ4wKMAnu5DIeSZUNlZqGYt1LcUWpsJnxkK/bUFsXKCNInfpPY/ZAHsn2zZAfxLbkKIv/D8G+E1b+H1Z8IHjsKXNsLAu4Kka4IsTUG55O8tHf+zZX8d8E+IcZRQL0FomCA0ixU+iBDa+gu9fYVhrsJ0W0GBpaBKX9Ao/3vLMBAs/ENOrsXxvdC6WPigSGhfJHTJF3plCwMThX/GCHMChcXewjpHwSdjQa+GcFT0hAhOyC7g+7UI3duFnq1C3zZhUIswokEYWy7MKBaW5h9UpR00RQh7XgmgjwXT+sIlaQEOCCgnd3JUGD0mjB0VJowKM0aF+cMHpdCDD70H9R2Hne2HvVWHQ+8OxiIEX1wFqLtCwlXBdz1B0fxB9pwwb/6geOGgfP6gdv6waf6wY/awc+ywb+RoZPBoovVwuuQAFitAewr+shcwnwgaUYfVqIM69GEj+vAT+rALfTiEPhpFHU0sH43Dj6YWjhdmjuFDRysth7hcITFSwAoV9OCPWtYP2/GHXRuHAxtHIxtHU5tHXzaO4ZvHS/jjJezx8urxN8QxduZ4q/9ot/mQV3MwuH3Uu3XYRzjs3zoaIR5NkY5mdo7h5OMV8vEa+QeO9AO3/WNz88cW5gcJfvx96pg/evSZctxDOu4nHw+Rj8cpxzOUo4XdYyTtGE37gaH/INB+kOk/KdSfe+SfVMIPFuaHcOUHlPmzh/mrl/lrkPlrjPlzmvlzgfUTyf75jXmMY/3Y4vwgc37SOD+Z7F8c1i8u9efBzs9e3r9aef/q5P2rh/driP+vCd6vWf6/lni/UPu/MPu/CPxfFP5P2v5Pzv4v/v6vA/6vQ+6vdt6POs6PRu7PDt7PHt7Pz/yf0/yfMP4PlOAnZv/nluAXRfCTLvjJEf4SCH8dCn8dC3/9fw==")
  static let ricohSkinCubeData: Data? = decodeCube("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")
  // Meitu G7x / Film Flash (506004428 / 506004112: 4395 + skin) & Flash Glow (506004421: 4393)
  static let g7xBaseCubeData: Data? = decodeCube("rdd3UFNro/d9spKQQgsltIRQpPfeQap0FASkg0jvVaQ3AREElCZNEBQBAcGCiCBiQ0BRUECxIGWDqECkmLJWnBf23ve+7+c958w8550385nfrMzk+vM71woAAGgYjBMGJ8ER0nCEGgKpj2S2QCJdUGhPFDoUjU7EYHKxmPMs2EY2lhtsrPc42GAoGBoN42NDSLMhdTlQlji0FTvahQPtzY4JxGGjObFJOGw+F0sZF0sjN1s3F3s/DwcMBwAcMG5uQJwPqSnAbEVAexFZQgksOUS2swS2C0T2OhLHJRJ7kxB7BwnXS+J8JMIJ44PvQfMCwkRAWQRlfAB9TAobKMWSJcVWKMXeLI3rl+cek+PZM6WAfyOP/6kmABNG7IELAZzCcGlpQFeK2U4O46vEkqTMVqDK3qiO69XhfqGH/6THt2UoSD1IpB0Sgokj/oIRBfikADV1wEyV2UODJVqHLUOXvcwQ12HB+cQOP23H981BgHKUSHMhwhSR+xSQCDk4Tg5OUgEMDwKOeuhAE5ZTJmyFhzgabTj7j3JPuvEu+QrsniBQAwkwdeQ/0MpwvAZCRh9ubYVwt0SF2GJPH2avOsrZ7cb9zIf3vS//eojgrwgiYMC8T38fQgfBoYsgGsLVrBBuXogTjuiUYyzF3uwtx7keBOOnIvn+iBPcSSYAZqg9cJO/F2MA5zVGSFkhzFwRvoHIKA9M3nG2miD23giel3F8n07xb5wmADZowBr191qjkJYIdgsEyRap7AS39kNExCPSQrDnw1mvJ+OeZ+Pnsvh/FAkCzpj/F4w9nNcBKemK1PBBOkQwp2UwF57EXk5nGyjgfHsB/62RH+6D/QfgidmDckdzHEMSPZmlfZkNo5B+mcxFFcw1+djeYtzzSq6lK7xAMPa/wvoxc/shhYOYVWNQRzKZYy8wV1xl7qpiHa7j+NTBA5xk3Zf4f2COw+AiUHyxKMmTKK00lEcJKucK6uZ91MBVttk7nEAG23+LNQXDmYIipqIUczAmxaigJnRpL/rBOOrtA3aghO2/hTqLZT+NEjyDUizFWNSiT7Riiu9j7k1i3r5jgQMYLAzDBUMLwdDScIwqgNVHYM2ZsU4YVm8M61+Jnf5XYp1/JYbBYNBobhRaBIVWxKA1MRgjDNqWBePOgvVlxUSwYxM5sHk4ljIctgHH0snB2s/JDuNEI7nQPNxoaV6sFh+LPR+rNx97BB97kgB7DoG9SJC9jMheS2C7RGDvEMLdJnI8FMLBeJlhAigsL0qYhFIRYTEXZfWSYI+Q4jgtjjsvjmuV5uyT5X4uy7PnlTzPG1n8qgo/jMAME0Uzk9CcwigZKZSeDNZJni1QkSNdlbNYlXM/Ma39xOb1+H7q/50YIMIMk0LtYRFD8ksj1dWYLTSwXhpscTq4PB3OaiPONjOuJ7b7ia0dFqA4/JmYNAqmhIEpoZDyzDh5BEkFbmiAcDbEBhuxpZrhSsxxTZZc/Q48r479K7EQIkwZDWhiAE00TAO1lxiv+t+JeVpiIu1Y8w7jqhw5e9y5n3rj/52YFhowxOwzQCF04P8k5u7xPyd2EAOYYwFzDNwEvZcY1gDxXxNrDMb9O7EcAmCJAWz+9D8klh76XxI7vJcV9p++4P+RmJrvf5PY90sCgCvmf5sY/MT/bWI3qv+VWAzL/zqxFNb/HxPjyEX/t4mhkbxsMF4BJrwwE5cUDKcM49AA2HTgbAcRbCZwVmskmxMzuzeaPQLLkYRlLWDB7lWGwPBxsOL5UHgRZi5ZJE4TiTNg5rBE4pxROC8MVyiWKxHLlcPGVczO1cDB3cnGtlclgMej8Hg+PF4Mz63AhdPh5jTFsTtwsvtwcgRz4eK4cek8uHwejgo8rokf1yPI8UCIE0bigZN4cELcYsI86iI8FmJ4b1GeGFHuQhJPrTC+TpinSZj7thi+T5x3VIr3lTR+UYkPJsW9B3OAEy/GJSPNqS/L4yKHD5LnyVXEVyvydiryD6gKvFYTXNAm/tQn7idmSoQpce0B5DlxMlxEWU4tDU4bTW4fbe5TWvhCbd5rZgL9ZgJjFsRPlsRNeyHKkf3EAE0coMkJqONYVDm5lTjE1NmMD3IcM+GKPITPMsdXHeLtsOR/4kR47yG06kP65Se0d4sB+px/wgG6bOxaHALabDL6LDY2rCfscAlHuIsd8Vdd+fvdBF57EeePC+2Gk/YTM+cEzHGA2T7sQRzOgIV0EKtqjXb1wIa4cuT4cFefwHf68z0PI8xGEteiiTvJRMAGt88aB1ixw63Y2ExZ+Eww0jYYc1eUfyBLog/7uUCu9kj8QAT/1EnB1VShrVwi3JlznxPHPgd2jA0LzhotZIdSckLa+CFj49CnI9iqEjh70rnGsvn+TswDB7hz/M2VHe7CinVg5j3y78QycpgL4rGX09j3Eps9z7ufWAAOfoID7reHbZ8Py38mZhDJ/HdiufuJjV/k3k8sgv1f2IBgln8S4zmBJAUzq/yVWCmyvvX/vMUSWf+9f0LFYHBR/07MtfhfibWw/q9usQu96Kcv0f/fbjEOjBQvUkoAJiXFJKnARFKE8anDeHRgnAcBTlOA0xqOc0ByeiG5ItBcpzA8+Sw87ez8aFYpXpwUESspiRRXRJDU4fyGcF5LAO8I5/GE8wYx88Yy82ag+YowfHWs/Hu/v80hiOQS4+CVJAqIS3KLK3AKaXAIGrHy2bPivdnwgWy80Ry86Zx8+Ti+C1x8jTz83Xj+AV4CIERCiYjhRcQOiIgpCJF0CYRDBEFHAp8/gTecwHeKH58ryHOewFtLwLcTeW8J8T4k8QNiRIS8KJusiJC0iKyssLEcyVmeFCFHPCtHqJUm9MgQn8qT3iiSFuWEVxSEt5REaFoHABkBmBoJqUbCKwuJKAlraQjba5L8NUhJ2qSzusQOfaFHRiLTZqJfzQ/sWkrQ9hyWhKkLwPSE9rDqEIjawgc0BE1NiK7mpJhDpFxToYZDQnfthF+6iM67HdjxlKB6SdACpGA6fDAz4h6ECQF/UIikT5A3FrC3FwhwEEpxFDrvInTtmNBjV5Fpb9HNYAlKmCQtUhJ2SABmR4DZ7mOzEuQzFxAx51O15XX1xod6CuT5ES4FCd0NEX4VLjofIrYTI0FNkARsBICjBMCJsLfIIwJ89kSCDZ+8HZ+VO59XED7pBH9pmGBnNOlpjPDn5APb6RLUXEnAWRDwJALuAoAnYW85nPh5HfhEnPBqrtzW/twJybxnYnmb0wTvZhPe5ousnTnwq1wS8OQDAghA4J/8+ZC+eB5PAQE3bhkfbq0TnMdiuDLyuC+k4XsK+J+XERZqRHauiAHB/PAoAXg4HxDOCw/jhYfi2fz5uH25hPzY5QLYD0axnshkO3OBrfkc91Al33Qj4Ws7ER7HBz/FB08R2N+TeHgcDzyOmz2UAx+IFQ7BqsaiHbJQsaXM9a3oW3UcI5e5PnfigVReIIsXSMcDGXggjQdI4QJSODFx7JxRaP64/z4xeDY3ULAPns8Jz8fBs9n/7xJj/18lxsuqTWTRFkFqSsK0VJk0NJgkNGAkTZiAAYzPBMDbwPFH4XhPOD6EmS+RmTcXw9fCRuDg0CZyax/g0JZCa2kgNQ3hiqZwSWtA5ChMyBsgBsMFYhGEDGZCMYpYgyG2YYm9WGEMrxZeQOsAQUuGV0Mdp6nPrmDMJmGNFTmGJflhCFFYQgoLIRtLKMYK1rEKtbERe1mEUSQtNhFNgpimrIS6CklNW1DOREDCHi/izSMUwk1I5Cbk8hBL8MQ6XqF2AdJtAdJjoghcWROlqMmjoCmhoKGsqKIlKWspIe4kfuCEmEikGCnjgHChqFCDGPH2AeJTCaEpSdJXOTHAQANuoM6mqy6grSyhpaSjJeuoLeuvI52tI1mhJXFdR/yhrvg7Q8lv+pKUg9I0A2mapQJgpQYcUkaYKeOM5UmGsvJ6smZmMh6HZE4eksq3lGiyk7rnKDPlLPP1mOyvozI0JxmalyJwWGGfnTzGWorXUkrCXE7ZRPKIg1Swk3S6s1TlMck2F8lRb5n5EzI7IXLUMDlalCLgIgc4ywDO0ntwjpLCR6Sl7KS0jkh4npCMPS5ZGCTZGCTZFyY1FSyzESlDjZWnnVQAvGQATynAc68CSZSrBP8xyQMu0kpOErbeYsdDxDJCJGpiJHpipMZPyfyRLPMrRZaWowAESAGBkn/zl+D0ERf2lJLylNDxFLULFjmVKlqYJNqYdmAoT3omV2rrnCy1SgGIlgCiJfc3XByIEEeFivEHSYj4iymcENEJEnFLJOWcFa7MFrl97sBEteTXBhlKuwKQKg2kSALJ4vBkceDkASBOFBctSoqSEAsjKUaQTOKIAaeFiqoI7eXCTy6JfrwmvnVHCsg+sC9nb0XhWaLwDBFEughvshgxliAWx6+ZJOBwmj/+Al9tK3/vZeJUh/C3+2Lwc6JAkej+nhMBCoWBQhJwlsiWJYRP5yem8Uun8+jlcHuc58y6wnVzEP+oS2DhgSC8WvhvVSR4BRFeToBfEABK+HD5eHwWl1A2m9JpVrMSbODl/cQejKOnh3Dwy6Q/CcEbCfAGAryGD17FCy/jwhax/08vikROO3GOwzKstgoIexUmCz2mg0ZM6oYwSQOYiDFMyBIm4AQIeAF8oQjBRKTgaWbBJoywAN5enP+IHN5eic1eDWVvCrc5Ahg5A+qegKIPTDoAdiAREMuEixTChWuZRdqYRe+ixTn4TEgkezlRO2Uha3Uea1OcxWFWo6NYNQ+MvA9aIpxZ/BRSNBspUoz458gBDFEPL2YrKmWrLHNIU/yQkZCFvYCBA6+6G4+8L7d0BIdEKrtYIYdIDadwK070NpfYA+4DKJG9NzBrAXkraeVDWupmB6VNrcX1HMTUPEnygQSZUwJip/lFywVFrxLF7hLFHgmJT4pIwVU1kXqWOB1LUW1zJR2zg/omlmr6bipq/srK0YrymUrylcoy15RkBpSlx5SkFtWkdnTlgYNacBszFisTflsTcVsjVQsDa0uD45Z6iZaaJdZq1yzVB6zVpu3U12xUKZaqNGtluosuYK0BuBnB3Y04jh0kHNWVOaKja6dn76Qd4qSZ665W467W46s1HqS57K/5K1iDFqBOj9KFuWoAfnp7mI/rcntoiHhoqbjqGB7T8gnUTAzSLAlUvxaq9ThMfSZa42eyNi1Zm56lD3hrAME6QKD2HjY/DYK3uqy3poanhr2fhl+YSnaE6qVYtd4EtalUja9pmtRMXXqePhCkCkSqAzGaQLgaEKHGFaoqFqyuEqxtEKB6JEz5ZLrS+VTlltPKz/LV54u0dku0aTW6QKwKkKyxL1ENSFTBnFQlxKnKxqqrRqoaRyq6n5LPKZKvK5TvK1OZqlFZr9OgXNEGUpXhOWp/y1ABspQ40xRFk5WlExVUE+WtU+SC82Uu1Mler5Qbv6q01KX6674GUKAEnFPeV6QMFCrDzyown1EQyFGSzFaSy5DTyZZxKZBKqJZs7JAe7pSd6ZHfHFKBlyvAqxXhNYr7e1FhX4Us+3lZ4RI5kQJJuTxx0wJx32qx7Fax28PiI3dk/ngiC2+Qh19V+FuTHLxRBt4oBW+U5K2SIpaLi5eKKZULWVeTwq4R6wZJz14LfxyVQPQoIm6p7G+PIrxTDt4lA++QhrdJcDQdIDRIiF0kqVQL2DTyBXXynLvPdec199wnvBRfmAJvqApXsAZLgAbCUwd21JTJ2pJJzxymaAGTsYZJOMDEPGGioYBwKlw4H0FqYRaTEApXIIaqCgZrcwXqswSaIfyOwo/7w9yCYRaRMOMoQCMOppICyBUCUpfgUp0IyX6EHD8pSOJAgLKUv7aYr6GgrymXryOr73FWj2CMTQTmYBRK/RRSORMud/bPI91IqX6ELKd4AEHKT1rWR1vZ56Cc9yExH0eC93FB9wC8RSiXSTROLYldMZdF4QKL1FVWqVusUoNYWVYFPx5FPxElPyU1XyNd70OqbkekvLzEnU6ImAULGcYStNIFlAv45OvwMp080oN8Us/55LDqx1k1fAW1faX0vNQNvKwPeR3W9fBSdTqhcChYzjBJSifvgHK5iOw1MdkBcbkxCdlZOWWkrTfS2gtn6S1s6a1g7Wlg62Zn53LM1C7w4KFoLaNMHb1zOhotRlp9BzVfmmjOHVRbM9OFe7vAfTwwPh58vh4S3u4q3i7GXs7Orodj3e1z3OyaPG3veFi/8rZY9Tb/5WpM8zah+1sBkc5/YQs/Rgh3lg511Aywsznh4BdkdyrYviLc+nq07dNEu48pNtvpVrQUM/ppe+CkA5BwdG+RMbY8sYdFIm0Vw2xMQu2dQuwCo6xzEw5dSbEeSLacSrdcP2NDK7KllxyGZx/ZA2TYARk2rCnW/KesJE5aasVaWURaHYs5lJJtXpZpduus1ctC8z9KLSjnzenldvB8q315f+PINCNmmCqkmRulWVknW/hkGmefM2koPThYa/q+3uxnswWt3QpearEHKDaHF5nuKzThPmMonm+iffqQftZBhxyjiHMGZQ0GNxoMX7aafLt9iDJoDa823VdjDq80gVcY7cGUGQiW6ssVGakXGpoVGniU6KfW67TcMnhyw2Cuz2T3uQX8mumfjOGtZvArhvCmPfocl3QP1Boq1hjplOtaV2oFNWrmd2oMPtN5OaC9/uIgvNsQ3m3wD0Sn3h54uxb/VS3xZl25BjWdehWnJpXoTsWaIcXRGdXFSV3EgPnf7hvv6z+I6NND9Oly39IS7dKVbVPVb1dy6VAMvy1b+lh6YEZ2YVFegZitSsjSEcjW40gwwMToIQJMmbwtmJyPMlkdZTI4ClN3hSl5weSDAJkEmFQeINEGl5EhxqsIZ+kIZRnzZppzZFqhMxwRKf5A4kkgNgMWnAE7mg9zyIMZFwC6FYByO6DaA9chkcKU5bK05bJMpNOtRVMOEzKcOFNOsJ9MYIlIxnplol3zmR2KkCZlcJ0/jyjdgmvxigUdkE9XUko31sywUU0+IpPkLJJ0QiAhnj8uFR+QyeV+mtO2iM28gkWrGaPazax4D67OLnGcqJIlpZqsqZ1sbZp8VC/xmELCCYn4eLG4FJGgTOKx0wTHQl6zKh7tZk71u1xqDzi0WeR9uLWTRQxTlIxS9M3ij9jFulnEHNeKjVWOOqXgny7rdlrSoVjUuEbYoJukOURQGSXpY3X8WUwSeS0SpKwSVO3jzB1i3V1j/exjYo0iEgyCknScclWsy5UOtcvpDshqT6rofFAxQDr4odwTWL3jhTwS5Dzj9Txij3hG+vlFh7uFRx/xyrZzLrWyuWprd8va8tkRq+kjh5Zd7BBBPoiYSFRMDG9cvHh8vEp87MG4SMe4sODwoLSogIpw/9tx/s+ifBcTfH7FedCiXcCMAES0DyI1FJEWwZEaSsqMks2I0koJtz4V6BsfGJXoX5Li25bh9yjvxMcCv61cH1qRB1geAM8+jigMRxSFIorCuArDSflBcjm+BhleDik+vqnH00771pz1vlPq+/qCz7dKH1qtD9gUAD/rhbgYgqjeE8xcGcRT6iFS4qlc4GGV7+maf9w/z+vMBc+WGs+nl3w+N3tQmt3BDl94uTu80R9e7wOv84Rf8sbUuvFddJcoO6ZX4mpb4ule4h5f5lbZeKy3xWn6phv5ljtt0Bfe5Apv89yDuOYBv+YOv+bGfsWFWH9Y9ZKrSY2rbZVTQLVL9tWj7b0uY71Hvjxwobz0RFx3QtzxQvS47rvhhOhy2MN9/YhEm6PGNWfrVvdjzc5RrQ7nbtkNjB6efnJka8oZcdsBcd/5bw/21nEPqteWeMte+qaD0c1jll327l02yb22jU+sRt7Zrsw6I0c9kOO+fxt12zdyDPnEifeRo+TQUdNhH9t+R+9+u8RBy4oxs4cfzBa/muqKNRuKNpgQK83wZ81xecboRFN4tA0sypHJ14vJ24/JIYjJJgxmEgvTS4ZpZQMqTYCmjkSzkUTzIdEGe2KDM2+DK8clN3R1IKI+CajMgpVVwvJqmBLqYSFNMO9GmGMrYHMPcFdWbNRXbTBTrj+sWOMiXeMuUu0jUOPPWZXAWpHBUlqBya1BJzUwh15F+rbBnfeO9AJOUiqNiuqNeroNdgfr3AxqfVQu+ktXB4qUx/OVZfEWl+PzarhPXeaMaGX37cA49TLbPYIfJWjVSerVKxnWG5vWOVtd9DQpC9IrD1YsjxO/kClWXCKce1HoVAMxsonX8zqXw22OQ4/ZHPGGNSTjGhnLOk2bagv7Ci+3sqBjZVFmZQkaF7KVS0sVTlfKJlySjros5tVFcu4TsHgq4MBlU4+3rSHZlis5XTzoXOHoWRHoXxbtXZpoU5JlUnTOMPeiblKtashlBe8b0vaPpO3GZI6yu17kOFYjcOyipFeFml+FlV+5W+CFsIjiUwGF6R5FRQ6Z5TYxDeZhrQZe/bouLzVtPujYYyMq97BFVBBDz8uGnNeNKj0cU3wioTg5tSg74eyZkORy/9gm98B+z+Nj3n7v3N1WfXxQKeeR2SXojGL+9GKJjGKVtHPmGcVumefCss5m5xWcz8iuS09vT0seyYibTYv5kRJJKziFLCtCnM/aW47SAqHzeTLnC7UuFFmXFXiU5kQVZ58tzWmrzB6uypyry96+lE67mARey0Q0nUE0n0U0n9l74GgqIF3Nl7ucqXcp0642xaf8VGJlamVDas/lpMlrKV+vnaJ2ngJ70hC38vZ15f4ph7MjXfhaslJbqunlk8cun4q8nJrXlN7UcWr45qnP95IpA8ng0wzEYBZi4F/bl4zoO4XviRPvjtXsirXqSPC7fiq+41TRjcSbD06+fhj9Yzye9jYd8SwJ8fTUvsdxf2F+FCcwGCl3L0LvbozzndjA2zFpvTEV/WGPJyI+TUT9motDvozdNxa1b3RPxB7Wp6GizyKUHodbPAz3ehgXNRR1ejjy2sug159DfyzEIT5n70Hu7acM5McM5Psk5OxJ5EwM4U2MwlT84cmUwKm0qLGY0y+jGl4HjnwJ+EE+YSzZYybRaSHcZEOoseIstmDJt0BlWAOJLkyxXkzR/kx+0UzeKUwee3dTNszqLMy8GbDREKu2kb5lL9HjJnbLm3DLm+tGIHtPKKonBd6RDbRXAm3NTJduMJXehGXdhkX3AgEvYRlKshcstG/aafa4qXd7KXaHyPSECndH8nelcHTls3acZ2ltwtR2oYtuM6cPIuIeAAEvgCRxmUJ1vR5To+5j5t1+Zt2hBjcilTqjJduThK7nCF4v5225wlPTxXnuJkfaIFvCQ0zAW2QSUfGMgvEtbfMeW9tuL4fOEIeO6EOdJzVbk+VbT0u1XzzQ3CRSf4N4/o5gdj9fzEOuE5O4RD7VIknrbmXbLiPHLge3zuDjHbEerWlHWzNM2vI02i6qNl1WrO6ULboplXlXNHKQ6PdKMJLToFTIoUvGqVPL9bqFd6dHYEdMdGdGeFuOR0u+fctFs+YGo6o2neJuldRehdhhKb9xyUAO23IezxuiPl1K/p0HQzodwtoDYtpOJbXlnmw+E3C53P3ypaMV7XZFXcZJ9w2inmr6vdYNZveu4Qju4A1ulwy7rh5z3TKh3S2pJTrzWm7elaLsy5Vxly+FXrjim9XtFj/kFP3qcPDnY5GYmCqWxFa25FaRhDaF5Gv6Kc2H0y4H5FxOyr9ceqG58nRdQ1xRS0z+vfCk8ZD4T8ExP6ITUbmVqNLGPdylzeIVzYoXLxtduOxa0RRaeTmlqq6qseH6pUt9FRVjNZXzNaU/L56j1ZUia8tRLZf2oFvq+ZrrJa81qjc3WLY1uLdUhFypPNNWe7WzfqCzerq7itx3kX7nIvSgHtlejLxb/6dadO8lwTu1sn01WrfKD3ef97pRnHKjrLizovte9YuBirWhMtrDC+BYHeJ+KfJZ9T+wj0uIw+flHhQfHCg63FcUer/4zEBV7UDp/eels8+Ltl6V0D9eRIwXwKfKEa9L/jZRwP7irPBYgcpIvunIWa/h/JSnpYVPS5pHi17PFqy8y6P9cQExlY98d3YP4n0hcjYPOXt6D+ebLInJbPVXmY6v86NeFaW9zK94dabnbfbHlZyfa4XI1WrkWsO+vYc9K9XI5VLk0lnh+TN7/1ePfioJnyvN/lR64UNh5+ecib0jO+nWskM2krftDvQ4iHQ58l9x5Kq3Yzl/mLnQEcjzgGUHMGUmM6XkMyWXMSVUwkLrYL6tMG8jiW5nhRF32ac+knvBj4QLjERwPY1leZyKeJwPH64ChpphA/eYbj9iuvoUVjYKOzsJO6On0OxgOOpuOBJgOBKq/jhG8elJyacnhR6n8wwVcDy+yDp0Gdt/D3N3BHV9HFE1BRTPwAoVlJtMTEac7Ud8D49E2D+LMX+YpvskVX4oS3w4X2j4osDQZb7+Pp7ep7hr4xy1b1jL5tBFUqqNOjbPDtk9c3EeCfF8etL9SerR4dPGD/K1HxbIP6yWGLpy4MF9kXtPSV3jgrVv+MrmuApFDa6pHH2m4/LE1uOZp8+ThIhn6YFDeZ4Pzh0dLjYdrNYcuqL24J5K31P5theSNW/EKt8RzxCtr8t6PlX1fGR64rFT0BP/8OH0U8MFJ4dKQwbLvQfrbB+2HXrQZ3z7iU77mEbtlGLpO+kzeOce0YDHCsFPdcKeWEc98ox/FJPyuDDvcXnOYNWpwTr/B60e/fecbj060vbcvGbS4NysZi6nfy8+/JFY9CPVhKfGyY+dUx8FZQ+nFjw8f/5hfcVgU85A28l7d0NvPQnseO5aNel47r1NDi7sDlfCkEDcsEzasHbWI5vcYb+C4fjih0VVw3X1j6+W3+sq6O9P7xuObnoeUvEmoPCzby5L3i2WkqE9QiXDiqUPDUoe2p+/H1BxP/nivQtXhzpuDPdcvjdQ3vPsXOtUwaXPWVXfs0rQNTfRbQOYK0PsrfdEmu8rXrlv1HbfpbU/sn0wrWugrnfo9oPBp739b27d+XKzZ/N2J7W7HdXThRrsQw307S334F2J/ruaQ3csB3s9h+5GDPXlPu5rGbk3PDrwYez+z/Fe+lgf9HIA+biD+WXv38bv8I7fkZm4o/2i58iLW55jnfEvuismejpe9U5M939930t7fwf83Id8fwP5+Tby4+393X/o5v90Q/Z9h/70VfuZVv/ptuzZ6w3vu3s/3P64fHP76w36WjdyuR25dvMfiNUO5tUO4uI1pcWrhl+a3L40n/xyrXqx5+qX60+XOpY3WmnkTuR2H5LyGLk7sG+nH7nTu4dz+47czxsHt24dW+84ud5Vs3776rcbj75fn99qodGuOiiMOMgOOUk9OCZ2102ox5Pvhitnizu20ZW52gNeEQKrSoY1FDI1NjA1tDKV32EqmYBVWEr3eyvP+CnOBMu+iZJ8e5I0k8g7nY6bzkHPFiBnqoDJK7DJPqaJMaaxGabBz0w920yvzFT7vMznjpvOhprMxOi9OaX+NkvubbbYm3z+t4Xcb6vZ3l7Bvu7DTrxEvZhDPlgEbu8AL7U17x62e+fj8i706Gy840zqkTe5pm/z1d8Wyb0pFp+qFXrbyv+ql/fVBM+L97jBRbbeXY5xZf07h468dXB5F+TzLt7/XeaJmQKP6WK7t+eN35Srv6mVm2yWenVf7NUrkbE50uA8f++20JjCofv67u8svWddTrwLCX2XHjdTEPXmfPhUteebWvu3l4ymrmlN3ledfKU0Pic/sCDZtyU7Iu04rB7wzjBg1j50xjv6XWT8TEHOdHn2dF3SdGPIVKPr6+s2k/fNXk8Yjb7TG1rU7N/SeybmPaIQPqMRNXMofsY1cSY4ZSbl9HRZ8UzDuemW02/aYie7Tkw+8Hj90mV8zv7JgmXfT9uHAsGj4omzSomz+qmztlkzPvkz0UXT+WUzl+rftTdMd5e/vp09NRj3+nXky7mA4QXPe5veAzzRY4S0Wcn0WY3cGfP8WddzM8Gl09lV05VNMy0t03fbpvuqph7nv5lKe/Eh/tGXiLvk6HtcaS95zkwLFs7InZvRKX1jU/7Gu/pt4uWZomtTDTen++7NDPfOPL/6Zqb+9afC4T9O39nI72W9OMpWP8XaNMl/aUq+aUq/YcqhcTLg6uu09qkLPdM9D2dGxt+9HHg70zO20PbkR/MArWsYc+M5emAC3f96bwn9E/L9rw72TTr2T4Y/nEobnqp+/ub2q7eTM7OfJqe+vZqijo5DE5Po58/Qr8f+wvZyVHziheqrUcvJCc+3LyOmXuTPvr48N3H/0+Tcl7c/F9+Ci9OMr+9QH0dQC/+yOIJbGJVYHNVcHDu8OOaz8iJ+8XnJymjX2sTzr6/XNt7SyVOMX9Oor09Q35//J9z3x5IbTwzJz+x+PDj+7UHmxpPLm8+HNyfeb0xsU8ch2iSK+hZNff8vs3tf94jRJvXA17b0l/600Szq86Zf48O7r2d+TZDpE3TwiZPiq2MK4+5yI55Sj71FB3wE73rjb/lydPtiu46jWsPhNzJhd0pht2phvT1Md4aZusaZrjgpjAdprYZrrMaqrJySWc4QWz4ttJzPs1zI8UcxeqkW/kcLsHQfmB9nmp9jmltjmtxmem2vPRpgtRJmuRJruZJiupitt1ygtFwotVgsvFguuFCLW2hhXbyPnR9Fz39Azn0DJneYXh8yGfN1XwnxXIn1XEn3XMl3XSmyWrxgvFypslgtu1gntthCWBzgW3jJO/+Ba24D93aH9ZWuyegRtxV3r5Wo4JXU0JWC4KXSE4tVbov11ssNxstNqovXZRYHJBZeis5/FJn7Tny7KzCldXjC0nfFKWDFJ3QlLmblTOpKefJSTcJSY+DiFbfFa1bLN/QXhjQWxtXmPyvMfZd9uys5perx9mDosk3Eqkv0cnDiSkr6yvmClfqClauZi51JS50nFnucF4csFybMviwafvyu+5aiOaUY+E47dsUobtEhedUnbSk6ZymvcKWheqX94kp3yUpv5mJf1OKQ98Kk28LC0Y+bh2co1jPSMR9UMlZ0MpYts1dc81dCzq2kX1i6ULfa2rLa27bS37g0VLL0KHXhTdziSsTn9cB3FK8p0aQPsqeX1fNWjAuWHUtW/MuWEiqXzl1ebb6+2tO9+vD2ykjL0vPixenMhaWUT9vx72nxM7ynP5IKl6VLlnUqls0ql11rlkObVrJaVyturHTeWx0aWpsYXp3sWZprWPpx8ctO2Ud6/jR36UeuygXBygXZugXdy4s2lxd925YSulfO9a40P1i9P7428erb7Pjyl/sr6z0Lu21ztEtTLDc/YAfnsQMLXL3z0rcXdG5+Ody7GNC7kDq4UDi82PVi6fGblfcfV79MLq6PfaGMfKA/msU8n8O8nN/34jP3q8+yr77oj39xePMlYPJL8vRC5Zel7oWlseXl5bWVndU/6EtL0Ooi5uM79PzHfxC+fFJZ/nxo4bPXyuewlS+53z41kxfubi1O/vyysbUE7i4zKKvotVn0xoe/be6vCHlOfWvOdvuj287H2N1Pxb8+tFM/jVHnV3cXKbR5iL6Ioa1gqGv/iZu2ogyuWEOrbtByNLRYwli4Bn15Tp9fpi3tgPMg9MFTecZdacpL8ZWP7PgJ8bEgkWdBgo+CuAeC2O+FYO9FIx9kwUdKYaNNsPHbTC9HmEa/Ms24K8+E6WzEaGycVNtIV9g4LblRQNo4x79ZyrVZwbJZi1hvgW/cBzbGYesfYN+3mL5SmTbd9WfCbcmxtpuptpsZVpsFhpulGptlcuTKA5u1Qpv1+I0W1o0B7MYY+vsc6vs6fJUGI7vYzUT4bkUfJ6f6knN9yEWum2WHN6vNN+t0NhpUNq9IbrQKrw/ybYzyfp/j+b6NW6VzbVrYznn4kIMCtpIitrIjyCXh5MoQcq3XZvPh9RbzzXa9zU6ljSGpjRcHNuZE13eEv9FFyKaun5wCtzxCycGRWynJW6UZWxfTyE0p5PaIzRvHyd1HN2+abwzrbExpbMwpb+zIr4LKZEO/ResoslMM2TeBHJ26lZO7VX3+Z3MRuauAfCd1szd4s89nc9h2c9Js/ZPpOsXgG2hC1gpfNI4n26eQ3dO3QnPISflbpeU/2xu3eurJ9y5uPcjbfJi6+SR0c9J9/YvzD4rDGuT8Uy1hVT+bbJ6zefQM2aeIHH1+K+/iz+qmrds3tgZubD1uIY/VkMeyNqcTN5ei1qkhP6DYbaXsVY2CzYOFm7alm55l5PDKrYw68vmrW+092w/6t0fukye6yJN15HcFmz+yNqnJP6Dsbcmz3xQubGiUbZjVbjrVkf0ayXEt5LM3fjb1bd0d3n72dHvm+da7u1sfr5DXGzbptWSocYf/wppw9YZMw4ZG44b5lc1j18mhXZtZveSqwa32J1vDL7enp7e/TJIXhsjkPjL95ibj3g7nla9cbRsCHRsynRu6NzasejZ9+zaj75PPPiE3vdi6+3br1YfthYXttY9b26/I9OdkxsQ29ulX7Kv1PbiJdfHxDY3xDfuRTd/R9dSxzbOvN9vmyE+/bM2tbn1f395ZJNPnyb8XtzEfvmLm1zGf1/eWdX5d/Mu61uKG3cIP35X1hLX1ss3N7m3y6M7WAmWLQt0GKdu/6RTMt0XM+rd/cG7+kNv5brz7w213I4S6mUdfbwY3B0HyLH2TDP6kg1sMaBuz+xOzu/Wnn38Ro//UA8lOINkf+pkBbdczdvoZ21O/yesQmQZtMRib3uqffdXm/FQ+nJB7Gyr9JkxsIoo0Eck/Fsn1PJ7jZRp2Mo95phw+1wR8vgd8fg7bu5jmj2suRmvtxmvupqrvZCvtFkjsFJN2SwV2y7l2q1h36pE7LfCdfvj2OGz7A2x7jWl7LzFf4+VYa8opG0q6DSXPfLdQf/e8xm61wm7Ngd16oZ0m3p2rHNv3MdsvUNvvmbe+I8hUJrKv00qML/WkFzXDi3rGm1rqRql02K2zoDTo715R3W2R3rkusjPEtzOK357j3vrORaaykR2Prvr7U2PDqJnR1LxoankktSaEesmXcvUopd2S0mmwe1N9Z0hyZ/LAzkex7Q2RLaoQ2d7ru3sI9Xg4NSqamptBu5BJq8+gNqdSOyKpN49T7rjs9llThvV2X2rsfFLZ2VbcosttWQVvOsVSvRIoQcnUhEzq2TO0uhLatWLazbO0uxm0gSjqkD/18eHdSYudJeOdbaMtut5Pk9hN2xSKSyrFO40alUfNKqKWVdKuN9HuNNAGamjDZ2kjGbTRcOqUF2Xx2C7l6A545Kdh2pZZHsU2n+JaQA0soSZWUM9U0xpbaL09tEe36KPt1IkG6uuz1Jkk6lI0hRL2Cwr9pZe/ZXSOYnmOcvQ81a+MElNDzWuiXeyk3bhDezRInxikv7lBm2mkfSiifsui0jJ3weRd9ZIt3YpdoyqKbR3FvZESeoWa1kYr7aa19tMHHtFfjdPfj9E/D9C/tFN/NNDol6hQJUX24pZC/Y5m067Jld0j13a9OyixPbSz92kNj2g9o/TRSfr7Wfrie/rqCG3rHhW8RYV6qMRGsti1Hbm2Hc3ru6Y9u853doPuU1MfUitGaK0TtIFZ+vRH+uoSfX2evj1JBceojHEaxwCZ9dk2z+Nt8afbWkM7lo93PJ7tRo5Tcydo1dO0W59oY8v0+e/0zU06ZY0GLtF+L9Ewc2TM/DZmfmtvCfPbil+2TRZ3nJd2wlYomT8oNevUO9vUyW3a2i6dQqVDOzTGDg2zRsZ82/7T1t4KfN9W/rllsbXjs7sbRdktpFE6QNpTkLYI0bchKgjRf0N0DGUXs0Pft0v9a8XpND063QUEQ0F6HgS2MMBhBvj5N7j1m077TWf8pvtqLgdoLgaozQerfA5X/Bgj/SFOdCae8CaZby6T5+Npjs/nMH9Uw1evwNfuAt/3LqavTFshOhvx2vQkTXqGOj1XATwrCRYL0Uv56RWc9FoW2iUk7RpA6weoz2HU9zDqGhP1FxMYaLJx0gpMtQQzLcB8I1qxDv2COv2iAr1GjNYoRG/mprWwUvsxlOco6nskdQ1GoTDRAlw2T3qBKV5gjhd41gsscwcv2oMN5uAVbbBFmd4uRe8UoQ/yUcfwlDluyncuCo2L5u2xFRUKpkSBmdHg2SiwPBysCQUbvcFWB7Ddgt6tB95Spj+UpL0Wo30Qo30Xof4SBl2P7/iEgkERYGICWJgJVmSAl9LAliSwKxq8dRy86wzes6AP69En1emfVWjrClS6At0hbMczDvSJA8NTwZQMsKQQrC8CW4vB2/lgXxr4IAwc8gGfHKFPWYBfTOibhnTQhG4bT3FMAd3TwcBsMOY0mFsEXqwCu5qgvgZoqBZ8VAg9z4DGwsE3XuCiE7h1lA660M0yKDZ5oEM+6F4IhpaAyRVgcQ3Y1AL134Ie34TG2qFXl6DJfPBdMrgaBf4KA8Eo0OgMxfwcaH8OdLsABlSCsTVgfhNY2w7d6oUeDUKvBqGZm9BcI/ShCPyWCdIyQUYeqHeBevAiaFENOlSDXg1g+FUwsw2s6IFa+6DBR9DkS2huDJrvh5ZaoR8NIP0SyGiAVGuomg10wya65RXQuRUMvA4m9YCF96DGIejOKPTyLTQ3C63OQt9GoO27EHgXYvRDMlepiu00jXa6YQ/d5ibodRcMvQ9mDoFVz6GuV9DwLDTzEVpbhTbmod1JCHwJMV4z+G9TiPepknep6g9oBwfpDo9B3xEw5gVYNAVWz0B3PkOvV6DF79A2mUH9BoGrEGMNwrzfxcxT9nB/pkh+pmos0Ow+0Y9/BlM+g0WrYOsqNLQOvd+G1qkQjcqAKNBvKgPzdRfznfIXtm8UyU2q1k/akS263y6Y+AusoIM3QGgMhFYhiArtf35DDMwmBUOmYn7S/iFJ/aVHpznT6aEguJ8YBA0zoPnfDMpvBvSb8fs3I0jrW6jW91CttQj1lVjV5XjZhSSJxXTSlxyB1QL82jmu7xXYzTrk5lX41iB866+LKUJ355Q2mKoJZqmCuXJgoThYSgLP84FVnFAdFmpCQlcB8C4APoeB72HgGhO4ywSGG+2cMgVTjMFsE/CMHlisDl1QgC5KgrXCUL0AeIUbvIaFBlDQcwT0AQ79dSTChZLkBaW6Q6e9oCJX6MJRsNoaajCBmjWgq0pQhyTULQw+4IVecEMfOME1DnCXBQw5Tj0ZBqVFQrnhUFEYVBkG1QZBl72gNnuo0xTq1oFuK4IPxaFXYtBnYegHCdolgF4naAFhUHg4lJEEFWZAlWlQQyrUkgTdCIXu+EB9TlD/IWhYF5pUgT4rQOtyIEUGdA6ne8dCx+Og6GQoIwMqK4Qai6C2Iuh2HtSXDA2FQQ+9oZEj0FtTaNEY2tEHqXrgkXjQNQXySoNCc6CEPCi/GKq/yOhqZNy7xHhYzXiUz3iexngRxnjjDi07gTuOIHiEbpEJ2p2GHPMhr0IovBTKKINK6xjNVxj9PYzHNxjjrYzJS4zpPMb7k4y1KGg3FAJDIZMC0KIIsj8HuZ+HAsuhkzXQmUbGpXbGrTuMx4OMyQHGTA9jrpbx6SzjWyaDlskAUyHD86BpFWRZDTnWQD71UGQzlNnGqOxmdPQxHjxiTI0x5kYZC3cZS60McgODXsuAqhia1aBeI2TaDFldgdyvQUEdUFI3o7iP0fyQcWeE8fIt4+Ps75UpxvenjJ27DPAug9HDUGgBVTsgrU7I9AZ05Cbk3QtF3odyhxlVzxldE4zhWcbsx9/f/vi9+fn37gQDHGcwxhhCN+jC9yHZPkjzPmQyBB19Ch0fgeLHoKJJRv07xt3PjNfLjMXvv3fIv2lrDHCVwfiDgZ2mYxahPRyLkMgCpDEH2c1AfjNQykfo7BKjZY0xtM6Y22FsUH6De9cR5fdvym/MGh3zHcJ8B/8Ecf6A5MiQ6Q7kufdSQIHO0hntIGMUYnwFf9P389rL5TdmC8TsQP+JYwdSpEB2dMiHDmVCjBYG4ymDsfr7N23/5/uf/wc=")
  static let g7xSkinCubeData: Data? = decodeCube("jdVnUFPro/f9ta6VQBJ6Qq+BAErv0nvvoBRpAez0gEgTAoi6sdGLdStVQRC3hSpIsdClWBBFWgJYQEiCBRPPzT57n/+c55nnnnkyn/nNerGurLz5ZkEQhIUgUQhWhmADCNhBwBdCDkJIMow6AaHLYHQ9zNUGcw/BmGmAoQHsV4CFcBAWB4nyQCQeSJcXssVCPtzQQW4omQvO4YJKUXA9Cu5A4BEEfo+AZYDaAOjtB+BEIRFRWEEM0haHrcUgTxEoVAQ6iodOCEKlAvAtPridFx7ihd/jwBIObPAAiARjFSAREiRHhDQUYAsS7K4EyCSIQoKo8nA+Ca4kwg/l4CEp+L0EWBEDLHEAa8JYTVhYA5bXBKoawEQbuOkiIdpIrA6KqocU6sC1enCzNvxcC55SB3Nq4IsmgE0B1gQQTIGcCVA1Q3aZAGdLJMgSibFCpVuh86zRFdboZmtkwBp+bwuWrMFXawCcEawTwDsAWUeg6oQYuKDsXFD+rqhId1SqB+q8N9cNb+4H3pjnPpgZH66V3ajNPSjgg2B8ELwPIr0HUfEBBr4oG3+0lz/qcDCSFII6G4a+Hsr94CD2yQHc+yO8y0dw6xE4sA/FHYbChyHSYYjyPqB3ALE5jPI6jAo/gkqMRufGoa9R0PcSuJ8ew00l8y0f52ekC4IYFHcUSigKJRWNKEcDnRjEMh7leRRNTkTFJKBOp6AuZ6CaqOinJ7DvcnjpJwUYZ4RAGgqdhhJMQ0mlIEopQCsFsUhHPLPQ4afQ0afR1FOoSxdQjfnovhLu12W4pYv8jCtCIBeN5KIFclESf6AUTwPNM4jpWcQtHx1ahI4oQVPL0AWl6IbrXD0VXK+rMPRbvIw6QVCK3sZXgpYoQSmUIRqlKKNLKOerqOAKrsgadPpNroIGdFUduvsu95uHmMU23HobP1LDBarRPNVc4tVohWqUWi3KoA7l1IAO/AsdcY+b2sad9whT1cXd3MH1spdr8SluYwCHaubehmnlEm3mUmhFq7WjDDrQdp3owF704Sdc1EHuoheY6nFM8wvuwTGuhdeY9Skc6hn3P0SecROfc6n1o3cNcNmNcAWNc0W85Eqf5i6cw1TNYVpp2KfvMe/muNeXMahX3P8QfIWRe82t8obL4C233XvuvbPcETTu7I/cxWuYunVMBwMztIZ5ucz9aZ17uzAsxC0CcStD3HoQty2E9YFwByDcMYjnBMRTBvPUw7xtMM8gzDsNeGmA5yvggXBYHA4risHswGAMsFgHDNYPgzvMjU3jwuRyYS6iMQ1c2EcozBgaO4vCrSDcLMANiWBxYlhRESxJDKsrwm0rwrUHz31AkDuFn/s0P3c5L1cDL1cHL9cLHHoWh1rBICwsgOSxOBJOhIQhyuO0STgrEs5LEReqwHVUHp0thyqWQ92SRj2SQr0QR38QQ6+IolhiCKyOxWrhhDWw8ppYNS2sqQ7OXY83RI+HooPN0MEUaXFVaaDaNJABdeS9BkJTBWsqADbGYk1xBFOsnClW3QxraIpztuAJsuSJteI5bsVTaM1XY4nrsMIMW6BnLdArFqhNCwDscVgnHrwDRs4Rq+qENXTB2blg93rgotx50jx4LnjzVnjxP9zD17+b77037uNu7OZubrAbi/HB4n0wsj4YFR+MgR/Gbi9u915sRAguhcxzjsxzPZzvwX7+5wcE3x8WXD4suH5EAIRhuMMxQmEYmX2YHWHc+ge4bQ9jvSKw+yOwyTHYM/E81xJ47yXwPUsSmE4WXErGM9KFQSSGOxojGIWRiuJWjubSjeG2pmC8j2LCjmFjj2JOp+KuUXmaqLzPsvinTggtn8YzzoiBZC50GpdgGpdUGlopDa2dhrbIQHtkc4eewkSfxmT9gb18AXenANdXzDdVLrh0kcC4LApO/Z0Y/x9oidP/j8TIxVwRJVwZZZjCUuyda7jeCp7X1fz0W4KMemFQ8m9i4qX/JmZ4GeX4vxIrbMBU1WF67vK8fsi72CKw0SEEqtD/JCb2f0usg7uqC9vSiX35lHfxKf/GoOA/iXH/d2Ly//fEHo5hxiZwi6/41qf4UU//TUz4/1diuPVF/v+dmOyr/3di1P/vxLZfR6KiEJ4ECepC/FYQvzskEAzxR0MCabDAWVjwCix0BxbqgQmTgPABCH8BIhCPKA4nKoYlKGPxu7B4e24hP278IS6hVC58LhfhIprQgMZ3IPgXKMIHhLAC8CwgDImJbAcmJi6qJCKsL0KwJ+D98fiDeEKSID5XkFAuQLgtgH/ETxjhJ3zgF/7MR2DxC0MkAo4kIkoSUVAQ0VUUtlbAeykIhckLHpMROCUlUColUC8p0CEpOCwm8EFc4LMo/6YEP6xJwGqJiGgJy2sJa2gLm+uKeOoJh+oJx2sJUtX5izT4ajT4WtX4hlX4Z5T4PyrxbyoJwKYErKmwsJkw0QyvaS5sYo53tSKE2IjEWRPSrYSLLPE15oKtFvyD5nwzZnzL5rzrZnzAWRjrJExwEpZzxKs5403d8PYu+EAP4RhPwnFPkfNewhXeog93Cw95Cc15CXz04NvczQd8CFg/YYKvsKwvXs0Xb+SPdwwg+ATiI8n4VDLhfKhwRbjIvQOizw+KTh8U/XhIhHWIAPYRuPcR8PsJMvuFdu4XMjgoaHdYaE8EYd8hoeRY/Nk4wvUE4ftHRZ8ni75NFltKEWcclwDRBK5oAj6aIB0ttCNGUD9GyJoi6HNMKPyYYNwxoT9S8VcyCPdOCD/NEn6XI7Z8WpKRKwXS8Og0vFAaXjpNUDlNUDdd0JIq4JUjGH5KMO604Ik/hC6dx/9VSOgrIbwtE12+KMG4LAVyt19kQoK5QlK5Qkq5Alpn+M3P8rvl8YeXCMaUCWaVCRaXCzZex/dW49/UCtNuiTMaJECpwDa+EgHxUj5SGZ9GGa/JJT6Xq3whFXzRNfxZ9YLFtwVrbgv2/oV/9UCY1iay0SGOVPNtw9XwiVfzytfwqN/C7arDOdzGBf/FE/mQN6uDv/CxQHWXYPtjwddPCYvPRDYGRVHNWFQrFt2MEW3FEFsxam1cBh3c9o+4AvswkU8w1EGe4he8tS8F2scFJ14JLU4Jr08R/n2LPf/vxPq5Vf4nsYBxrsP/nVjRHLZ2kbedxt//XnB6TmhjBf+fxAT+JzH9/04scP5/JbaBadvADK3jJpf4vmwIQJASD6QsCimSIBlNSNIcEnOFRAMhkShIJBkWOQOLXYbFGmDxblhiHEjOAKnPQBLCKeN4lMVwysoYeX2MnC1Gyodb8gBaLBktnoMSLwNi9UC8HYgPwRLTQGoeSH0B0pAoCSumKCqmqCRK1BeWtSPI+OBlDgpKJQtInRaQKhOQrueX7uCXGeaVmeGX/cgry+KThZQUMMokUUUFJSWSPkneVoHoQ5Q7ICeTIit9UkqqXEq6TlKqU0pmRFr2g5TsRwnpTUlZSFMOq6Mgqi1P0iXp6JGsdOU9dYhh2tLxWlIZGhKlO6XqlCU7dkiN7JCaUZL8rCS5qSwJm8hhzYgi5kR5C6K2JdHEQs7NihhqTYyzIWZaSheZSt40E282l3hmJv7WWJRuLMY0kgCOchgnOYIzkegir+4iZ+om5+wmG+wlF+tFTPeSK/CSq/SSbfOQGvaQmHEXX3IR2/QQBbtluf2IBF8i0Y+o5k80DpB1DpbzD5SJDpU9HiZzIVTuRrjc/QPy/QeJ0wdlPu6T/hYmAcLluPbJ4ffLyR0kquyX23VI1v6wtF+k7IEj0qlxMufiZSsSZO8nEvuT5d+lyS+nKLDSSSBKFh0tJxQjJxtLVImTNYiTsaPI+B+TOZAsHX9M+mya1HWqzP1s2ecniO9OyS+fIbHOKYI0WVSarGCarEw6cUe6jF66jGWmtPdJqQN/SFNypXLOSF2+IHWvSKavWGa6XI5ersi4sgP8IQNyZfjPyEqfld1xVkb3rLT5OUnPfMn9JZJxFyVPXJIquSTVdEOqr0Z66qYMvY7IuKMESqVAmQxPqbTERRmlS1KaFyVNr0i4XhMPqxSLqRXPqZcsbpCobZB8+kDqTZv0Uqs8o52EVEsiNZLYWinxm1KkmxIadeImt8VcmsTI90RjHoif6BAvfixxq1vycY/Em2dSSwNyG8NEVLMEqk0S1Soh2iap0Cqh0S5m1CHm1CUS/EQk+qnwiSHR0jGxWy/FO15KjL2UWJySYUzLoZ6KoZ6JoZ6LCT8Xk+8XUx8QMRwUdhgRDhgnRLzEZ0wTSudEbi2KPVqSGJqVmFmUZKzIoF4J/YP/lZDsKyHVN/wGU/wO7/kD5viiaXzZH/nLvwreZgg9YhBG1kXffBRbZYhDkAEPZCAK6ZMgXW1IxQxScoJI/pD8YUg2EZI5DcmWw3K3YLlHsNwYIL4D8itAHsIZYHEGojgDJayBAUbThlttN7fKPi7FRLR8Nkq+GBBrYGIzTHwKy78CpFlA+gxIkJgBVsxAVFSfJKqvJ6JljVfzFlLZj1dOFFDMFlAq4Veq5VNs51Uc4lV8z0NaxikycEqQsj5WSV9UWZ+kpKenpG2joLFbQWOfnGqSjMoJqZ2lUjtvSql0SKoOS6jOiKusiKttiqtB+roYAz0RfV2Svq6urpa1tpaPttZ+DY1jGuo5qqqlqmp1KqqPVNVGVFRnVdQ/71TbVFGHrbW5rbWFrbTkLbS0LbUtrbQ9bbRCLdQp5qqZ5mpFpqq1Rirtu1SGd+2cNdj5xWDHN/0dsLsmt7smwU1T3k1L01XLwl3T3UMj2FMzzkuDuluz2FOtxnVHs5vyoJvyOzdFuosS00kJ+Gtw79Uk7NUk7tXUCNAyCdBwDtYICFGPCdXI2KdxYZ96Rbh66wGNwTCVD2E7VshKrGBFcEgDfUgDf1BD7pCm+iFN48PqzkfUAqLVjkSrplHU8hLUKhLUHiZrDCRrv0vV+pSs/i1FHVA0UBQNoVh12ThN9QRtw3h1+0R1v0TVwykqx1JUzmWoXc9Se3hC/fkprXentJdP6zDP6SEZ6ki6mmC6hgxVXTVTw4CqZpOp4nNS5UiuSuLZnX+c3flnoer9YvXnlzSmyzU/XtTdvKKPnFFDzqrxnVOTOqu285ya3gU1q/Oq3oU7DpYoJ1zakXN5x8XLO5sqVZ/eVJuu0/xYp8Ns0EMuq27juawqfll1x2U1ncs7za4qe1xX3letFF+rmNOgdLFpR2PTjr4HKm/bNZY7tJhdekidCnJrJ1edivgtFcU6Fe36naa3lVyblMLuK8Y2k053KpY/Vr7ds7Oje+dUv/rSoCZzWAfVvgPVpozq2CnStoP0aIdW5w7Tx0qu3YrBfQqRz+Szh+UvjZPqXip1vt7xekp1eUqD8VYb3a/0D/yAkvyAsuaAkvGQgtOofPC4XORLYva03MU54m0aqXNJcWR+xwJNlflRHf1G4R+41wqyUwpq0/JG03IO72UC5mRiaDInPkpfXpe5w5TpYhLHGUpvPymuMXbAsD0OtheB7RQgG23I0hza5Qzp+kJa+yENCqSRBauVwmo18M52WGUYVp0GqktADcbZ43gcxXgclDD2Bhh7O4yFN5dROJdBLEonE62dD2tUwOp3YdVuWH0CqM8A9RWgDovaYcXsRcTsSSL2uiK2NsLmXkKGYUK7KAJ6GQI6hfyalbwaD3g1n/NoTmE1aBjNr2gNWMkGo2QvomRPUrLTIdnakCy9iaahcobxsvpUab1iaf0aKb2HEnr94npvRfSWRPUYovqwrhVG305Ez5akZ6ura2Ola+mtZbZP0zRe3Thb1ah4566bOw3bdhoPKhnNKBmtKBltKpvAVhbcNjYEWxsFWxsdGxsraytvS8t95uZHzcxPmFmUmZrdMjF7ZGoxbGL2wdj8i5H5N2Mz2N2Cy8tSyNOK6Gmh5W5h6W7p5WUV5m1B8TDN9DQtcjOpdTRudzQZdTSZsTdedTD+5mACB5qhgs3wweZyweaaQebmQZauIeZBwRaxYRbUcIvC/eY14SatYUYDYYYz4YbLZENmiCF82BSJMBWMMJWJMFM7Ym4WYekcaRYYYxYda0Y9alaYYF551OxhksXQMfOZJNNPiUbfjhqCBGNw1FTwqIlsornaUXPjo+aOiRb+SSaRaaYpaWZ5WaYV2aYPT1oMnracOWP96ZTlt1MWIMMYZJnwZ5rIZJmoZpkaZ5vbnDD1PWUSccYk6Zxx7jmTG0VmD4rN+8ss3l+2+nTV/tufDsg5I+SCMW+escQF450XTAwLTG3yTfYUGR8qNTx60TD3mvGlK0b3q02f3TR/V2/xqcGOdccBuWKIXDXCXDUUv2qsfNVI/5qx5XUjj8pd+6sNEm7uym3cdaXJ6M5d4+ct5u8eWXzqtPvW7YjUGyL1u5DbhqL1hor1hrqNRhZ3DD3u7Qq9rx/XrH+6y+BKn1HTU5PuPtPpIfOVEVvWmB2qYxfq0S5U5y7CI0PSYyPdx0aWPUbuPfqhT/RjnumeGta7OGHQNGXUPWUy+cZs+b0lc8YWPWCAHvyb4KABcXiX9sgu8xe7XF/oB0/qxrzWOfFO++K8TtOSQdey4RjddHHZjPnJkuut7n/ITOtpvNMzndF3mtEOmtOMpmmd/Khx+at6E1Ojb1N3cnPX7LrxOtMYhn1xsK8I7EOCdmtDXtaQpytk6wdZ7IfMKJBJFmycDxtWwPoPYL1+WG8K6C0CfZhnLw7nL4rzV8T66WP8bDG+e7hdw9COcSibDJTVBcT8OmzSBBt1wYYj8K5poLcMdsGivlhRXxFRX0VRX11hH1uRPd4E1zBBBwq/TYaAVR6/+Q1ek/s8xr04w1fcu+bRu1a3jyj5Yki+woo+JEUfXZKPjcJubwX3MDknipwDVcY6T8rihqTZA3Gzp2KmUyKmdGGTdYI5rOeD0fMV1tujoOejp7fHWmePt45HmKbr9t85Vd22cKdV1U7r5p02/TtsppVslhWtGYo2sM0eLps9BNs98ja7daz3WNvs2W3tFWrhRjF3yjRxLDF2rDV0aNvlMLjL8b2+wyd9x019Z9jHG73HG+/tTdztrb3by2q3t5eXZ7iH+1F3tyxX1xIXt5vOru0u7iPO7rPObp8dXb87u8PhHuhwT6FwT9kwD81Qd3Oyu1uIR2i4JyXcI4PsVhTqWkN2bg5yGghwmt3r/MXf8bu/ExzrCmKdBWJdZWJc1aPdzKLdXaPcQ2LcY+LcqInuRcc8apM82hLdBhNc3ic4f4p33DzqDCe5bBNIdpFKclFPcjU55uqc5LY32T36uFtqulthtltNtkdzjsfAKe8POZ5fTrp/z3EHJ5238eY4S510Uj3lYpzj5nTSze+Ua0Suc8p5l3MXXCuK3JpL3QdKPWcu+3y+4rt51Q8UOG7DFjpJFDntLHQyLHJ2KHLdXeRyuMwp6ZLjuT+dr/3p8qDafeCm53S99+d6v807fsgNh7/9aS96w0HpupP+dSfbCmfvSuf91U4JtxzONTldvedy775Lf7v7zKM9n7t9v/cGIE32f7trL9zkQGpy0G1ysr3n7H3PKfyBY1yL/R+P7K89dW3qc3ne7/ZuyOvzqO+3CX90t8M21GN7wW4HYreDTrejdZ+T9xPn0GeOsc/tc4btr0w4/PXWpe+t29S0x8r7PaxZP/SI3d9e2PGO2BNfOGi/cLSecPaacAqddIh+ZZ/zzu7SnE3TksOTT26vPrkvrXhuftmNfm+3jeu9zTap93YaMw4Ws46e8w6hC3axNLsTH20vrVn/xbJ78s3+zQ+XhQ1XxqYHDO/DwvuF4XAFOFwTCrOAyO5Q0F7I4xDkHAc5ZkIOeZD9ddj2LmzzFLaaBFbzwArGHsDhjojijihiD+liDllzH/Tl3h+G9otHeWcg3hcQt2vA+Q7s9Ah2HITt3gIbGrCDRcIxIodERA+RRA7qEg5aEw744PeHCflTBHwy+L3z+N2v87n8xePci3N4yW03h9h+BLawQjhG8QCBdECBdECXdMBaYb+3wv5wYkC8rF+G9J7zUh7XpdzvS7g+EXN+JWw/h7dbwzvAWmHcugcIugcUdA/o6h601tm/R3t/uFZQvLofVc2nQNX7xk73Bzs9nii7TSm50RXd1hXcYIswtFU43mY/0Xq/ts1+S6v9Xpb7wizJFLMAqqlPgcnuSiPvh4be/UY+0wa7P+rvZuntgT3D0J7hQl7hct7hWt77LL33eXqGh3mR492CM1z8Cxz9qhz92hz8hhz2zjjs/Wy395t9ABwWhtoXLrQvVG5fuOb+feb7wrZPhIWHxZNDMkKCi0LItYFBHcHkocCQuYCg1SDy94BQEBcC4oMF4kNlEsjq8aFmFLJLLDkklhwXT6YmkAsTQmoSgtoSgwdig2ajQlajgn5Ek+G0QPh4CH96sNTxYNX0EOPUYJeUYHIKOeZ4cNrxkMJscu2J0LYT5MHs4JkTwZ+ygr+fDIL/8IfPBOByAyRyA1RyAw1zgxxPBwbkBkfkBqeeD8orIFeVhbVfDBu4FPb+0oHPl8J/XCSDYl9Q5s9VtlesbK9yWaBBaaBDaZB/afCR8qBjl4MuXA++UUFurd03XLfvQ/3+L42Hvt2JANV+oGbv9gpX+5Gq9+pW7bWtDvCtDjxYG5B4c++5pr3X7of8dZ88+Gjfu84Dq92Hv/VEIH/5Ig/8tgne85O/56dzz9/2YZBvc9DB5qD4lsDcR/7XnwQ/eB7a9zzs3ej+L2OHvo1HoHr9UE/9UE/8+J74Evv8tfv8rZ8E7HkadHAwiDIQeGok4OrLwAfvgp++DZ1+F/Zl9tDm/BH0mA963Hcb17ivzLif5uRem5eBu18GHngVFPsqIGd678W5vXeXAp99Jr/5FL708cC3tUPoWd//kJj1U5vzs5jfu2cx8OBSEGUp4ORH/8urfg9Y/gPf907/CKGzQje/hwOQiAGJBJAgD+I1oHhTKM4JigmBYiKg4EQoMBvyL4D8rsPed2GvHthzDHjNAm+APY7FHhfBHidh0nQwaVZcaZ7o1APo5ET04UwkPB8hX4ED7sABj+G9A7D/a7B7EfgAkTSMSBpBJFVBJFVHJMUSn+IllBImmBwveCRDYH8ef+h13uB7vIG9uMCXGJ859J6PYA9QTMWQUgmkVHmFFB2FZEv5FG/55DDisXi5iEyZg/nS+29Ihd2XCHkiFvRS2H8B778m6At0krl1UvA6yfI6KVpaSZZax7y0ksK1khI0oqhqh/NVD/ypEnZfJbRPOfi1UhCNFPBVfi+wTEZbJglZJhMtk7SsjllYHvO0PBZmkZhgHpNpFlVocrjCaN99w/CnhqFT+iFLemSGTgjsnoTyThL0SpLzStL0SjT3TPTwTAz1SIx3j810jcl3jqhyPPDAYV+/w/5phwMf7faz7A4A8jEQfkxw3zHZ/cc0whPNwo+6hSaGhh49GpqQERKVHxRVFRDRFhA54Hdk1i/is0/EN58IkJgIEhL5ExJlEhLVE46aHT3qlphITkigJCRkxsUVxsbVxMS0R8cNx1Bmo2O/RMf/iE4AWXHb+DIp0lnxqlnxJpnxzlRKYHpcXHpcBjWuMJtSlRXbnBE7lB47l0b5khL78zgFFMRuwxXESeTF7MiP3XUh1v58TMC5mJhzlLTzcfkFlJpiSltp4nB54mx5wufS+B/lceBaFLgWg7oWJXI1SvFqlP7laLtL0f6XYiIvxiRfism/Hne9Mq79VuJwXeJsY/JqY+r3xmRwO/IfQrcj5esjtOsibW9F+dVFR9XFJtXFnbsTW/kw/v7DhOHOpNnulLWetO89x5G2iH/wtUbItR7Rbo20bonya40+0hZ7rCP2bGfsn32xD/vj+58fnR1LWxtP/z6RgRqMRPUfRg0exg5GyA5Eag1EWg9E+wzEHBmMOzYUe2oo5spkzP23lOfvEqffJa/OpX2fT0O/jvgPyVdHNF5HWr2O8nkdc2Q67th7ysl3MZdmox8sxz7/Ej/1JenzavK3tRQ0PeJftCOEhUMqtAhzetQeeszhZUrSJ8qpzzGX16IfMKMGfsR82Ipf2kzc/J4EABUDsgkgiwgyNaFMEyjDCUrfC6VRoJQUKCYHOlAAhVdAoffgkD6YPA5CZkEowJzCYs+JYM8qYs9qY85YcZ3xQueGoXPTUKeykMQLSMx1OKIJOtIFHxqC970B4TSwHxCyMcJnhIXPkITPaBNyLQm5nkK5YYKnkwRPZgsm5fPH3OCN/osnshd36CXmwBzXgS/IfiCfxU3KJSicJpHOaCucsVA47Uk8HUo8mULMyZZLzZc+WikV+5d4VJ9Y5GuRwwv4A1+FDgLNTC6t03it00Tt01papyy1TnlongrTyDmmkZOtnlqgmnhjZ9w9lZg+5eg3SpE0xcNfiYeBRSba8pSQ5Smi5UlNq1MWlqc8LU6SzU8mmp/MMkvNN0mqNEy4bxj7dFfsG/0oul4EQycSuGYiXqcEvU7JeeVoep409zzp4XmS7JGT4J5zwj2j0CWlyinxgUPCUwfKlH3csm000yYaBGeB0FMCYSdlw09qhp80Dc9xD80JDT1BIWdnkTMLg49XBCY/DEjs909473f0k+/RTZ+jIC4LUE7yxWXLJORoHM0xPZrjknCCTDlBoWRnUbLyY1KrolObo1IHI9PeH0n9HJH6PSINHM8E1Gy+zGypzBy1rBMm2SdcqNtffyKOmp2ZkZ2fTq09Tm1LTR9Oy5hNy1pLyfiekgEKqaAoE1uUKVFE3Vmcuas406GIurcwM+ZCRnpeZn5BVlXpidaSzMHSzNnCrLXCzB/5meB6GriRsU34BpV0I13/Robtn8f9r6dHXTuedpWad51aUZnVVpczXH9yru7k2q0TP27ngDvJ4G7qNoGmVPk7Kdp3Um3uHPdpTI1qSE+5nX6+MePGQ2pra/ZI5x9zXadWe87+7DsHHiWCzuRtvJ1Jsp3JWp1p1p1pPo+ORz3KSOmknu3KuNaX2TKUPTSQMzeWuzZ+7sfkOdRIMmo0CRk5xjWaLDOaojmaZjWctmc47chIRvII9cwY9eo49cHbzMGZE+8/nFpbOPeDdh71NhH1Lhn1Pmn7QmL6mPq7FMt3qXvepR15n5H8jnp2NuvKXMa95YyhL1nvV09+XM39uX4G/THpXyuJgivHdqwkma2keq+kRXzMSP5CzV3NuLqW/pB1fOhHxoet7E/fsr9tnQIgHwOKCaCYCAo1QaEJVOAE5flB5yKgc5nQhTMQtRQ6VgXF34coT+D4CTh2FsQATDkWe00Yc42EuaaDuWrBddUDdSUUdSUOuXQKKSsGJ2/A6Xeh411w8iCcOA0nLYIEQCjDEK4Ii1wlCV/VIlyxIFxxF7pCFrxMEbx8UrC8hP9MBV/2fZ7MXmzqJCZlHp30CUkE8qXcClcICpcVSFe0SVfM5S97EC+T5S4elbt4Qq68ROZspVTOfcnMPrH0V2LpC8JJq0KJQKMErXUZr3VZXueyltZFC61L7poXyerl8erlWerlpeoXKlRO3t+Z/WRH1pQydUkxfZ2YAsxKEMtLghYXiZYXNS0vmltc9DC/SDYtjzcrzzK5WGZSWGX0xwPDP54a5LzRpy7pZ2zoHAeuJcDjkoB7uaxHuYbHRXOPS+4el8juFymu5dmuF0tcCysdzzx0+OOJ/Ykp++xlW+qGdQYgl4DQcj5yuXRouXpouUnYRVfyxRByeVxwWWZIWUlQUfXecy17zz73y33rl7Pim83YnQFiS0BcGS+lTCquXC2h3ORouVNCeVB8WVxcWWZsWUlsWXVMfnPU2edRZ95FnPp45PTmkdOAWgKopThqmWRGmSq13Ciz3DGzLIhaFp1RlkUtKzheWnk8/8HxvP7j52dSz38+dnbz2FmQXwIKSzH5peIFZSrFZYZFZQ7FZYHFZdFFpeklZQUFRZX5he35RcP5JbMXCr+eL/lxvgRUFYCbxduEqwuVqksMakrsa0r9a0uiq0vSq0sKKoqqasvabpUN3SydvVm2VlX2s6IUPMgDLfnbBFqK5ZuLdZuL7FqKfR8WRT0oTL1XWHi/5Mb9ktb2SyNdl+e7r6z2XP3ZcxU8yQPP/oZ7VijztFDzyQXrp4W+fXkRPfkp3YV5vcUVfSWtQ2VDwxfnJ659nbj+89UN5OV55M357UW9OS/1Ok9z8rzVZN6eybwjE/nJYwV5k8V/viy+P1Uy/OHi7NzVdXrFT3oFav4MMn8etXh++0Js/pza/HnL+Qu75/Ii5vOT5wrPLxRfp5XcpRcPfSmd+Xrxy9drP5l/otbO/gf263nS2jmjtfMeaxcOreYnrRWe/1r850bJPVbR8I/CuV9lq1tXvm9dBaACA24SQA0RVKmDShOo0hGq8IOuH4FuHINu5EM3rkH5tVBOC5T9DM56CWfOwzkAU4/B3BXB/kXC/KWDuWvBddcd3RSKNCUgjdlI42VQXw1K/4LOdkNnRuDT7+CTS/BpQLiFEb5LIDQpEJq0CU0W+EZPoSayQGO8QCNVoPESf91N/ksPeQue4vJeY87Po//4ipwDxFtcCk0EhSYFUpO2QpOlQpOHXGOoTANFpiFTpqFM5nad9I0WqZKnEoWvRC4sEs6tE/KA1i2UVqOQdiNRu0lLu8lCq8lTsylMsylevTFbvbFY7Xad2o1mlbJnO0umlIvpioVMxWJgVgcsGwUtG+QsGjWtmswtmzwsGkPNGuNNGrNNGotNGuqNq5uNLz0zLJvaVbKsV8TULwZudcC9gd+zUdajUdOz0dyj0d2jMczjToJrQ6ZLY4lLwy3n6haHq/0Ol6fty5dti5l2JYBcB0IbeENvS4c1qoU1mIY2uIY2hJAbKeTGzJDGoqDbdUE3WwKu9ftfmfIrX/Er++ZXDuLqQHwDNr5BIu62KqXBmNLgHN8QTGmkUOqpcfWFsfW34upbom4MRF2fjrry6cjFzYiLgFoHqPVcWfXimQ0qWQ1G1NtO1NvBmY1xmbczMm4Xpd++lV7fnFY5mHrjfcqVL8lXviVfBgV1oKgeFNaLFNUrF9w2LLztWHo7qLghpqg+o7i+qKi+pqC+Ja96ML9q5kLFWl7F93MVoLIeVNVvL6G6Xqnqtn71bYeausDa29G19em19YW19TW19W1Vt4ar62ar675W1W1t3996828dtfytN+U7bum21di11fm11UW11aW21RW03qpprWtvrR/pbJzvbPja2fCjsx4ZrP4HdrBaZvCm9mC19UC179DNyIFbKf21Bf23qp7fau6vHxlpWhi/u/bq/tbUA2S6Cnn3L8l3NRrvaqzeVe9+Wx3xtib1Tc2FVzVVU/Ut0/WjHxrn55rW6c2/VlqQ5UpkpfrvXa4UWalWXa4wX670Xq48vFSZTK8+T6utpNc9XKkfWm2Y27iz+vX+L2YzslmF2qz4D3lWhSGr0o1VeZBZeYxRfZ5RU8mqe8C6OfT91gL79vqvuz9/3QXgHga04EGLHGhWBw+NwUMn6KE/dC8KepAMPTgLPaiC7jVC19ugskGoaBouocFFANOJwfSJYJ6QME+0ufss0X0eSG8Y6IkDPVTQUwp3N0CdrVBdL3RtHLryAS5fgcsB4RG3yBMCoVeB0KdN6LMk9HkK9ZEFe+P4e7P4e4v5eur5ujp4G57jqqcw1+noq1/AZUB8hFbowyv0KSj06Sj0WSn0ecr1hMr2xMt0Z8n0FMt018t0dUg3PBWvnhKrXBa+8RV/DWh2INq9gtq98tp92tq9ltq9Xlq9oRq9Ceq9Weq9xao9DaqPO1Xu9++8+UapelmxZoNUCcwfAateActeWateTcteC8teT/OeUPOeeNOeLJOeYpOeGuOuTpN7/Ub1U7tuLevVMPWqgVsn8Ojhc++Vce/R8Ow19+j18OgO8+hOcOvOcu0ucumuce7ucmodcGh8Z1/30fYW0/YmCO4C5B5caI/Uvl610B7T0B630O6QkO74kO7s4O6iwO6awO6uwPaBwL/e+dZ/8mvY9K0HcZ0gvgcd1y0W360S/9go4bEzpTsovjsuvpsa110U030ztrsz5tFQ9P2ZiLufIhq+Rd4GmV2A2r1NJKt7R1aPYVaPU2Z3UHZ3XGZ3RsbjImp3bUZ35/FHw2nNs6n3vqTc/ZbaBPK7QEH3Nnxxt2Jh166iLqfi7sDi7uiix+lFj4uKumuLujqLOkcKWj5ceLCad//7ubugsgtUd2+vQFW3QvVjveouh9rugNru6JrH6TcfF93suXmru6O2e6imfaaq5UvFw+83HoDmrn/wNXfJt3bptnTZtT3e2/44qv1xWtvjwrau6vau9vbHw22d822dX1u6fm7fPNwKRjq3YUYeyQ536I522Y50+o92RY50po10FYw+rhruah9+/GK0Z3Gyb2O89+dYN5hpBbNt/5Cc7dCYbbeee7Rntj1y9lHqh0fn3z+qnHnUNtM1/KFrfuHpxtLzXyv9yOdW5Mu/hL+0q3xpMV9t917tOLTanvi5/eyntoqP7a2fOodXHy8wn3xlPNtiPUe2OpCfrX/vfyNudRj+bHfdat/3oz3+R3vu97aK7+0t3zqHfnQu/Hq8we7dYj8F4AkX6MeDfjnQrwH6TUG/E/TcD3oaCT1NhvrPQP3XoOct0PMn0P0RqOY9VLMCVwGuES7uSQLXpALXpA7XpBV60gNMhMLjFGgsExrLh8ZuQaO90PAg1D4J3Z6H6lfhOkAYQQtPEIQnFYQntQiTVoRJD8HJUIHJeL7JLL7JIp6JGtxYL250CNPxluuvJVQjA7kD5IZR8hNCCpMKCpPaCpOW8pNexEmy7ES81ESW1ESx5ES15ESP5NiQeMe06P0VkftMwl2gMQK0JgQ1J4haLzW1Jiy1J720XoZpTFDUJjJVJ4pVJmpVJrpUxod39kwrP/ys1MxSeADMR4DlBJ/lhKzFpIblhIXlpKfFZJjFZLzZZJbJZKHJeI3xeLfx2LBRz9tdzZ8N2r4ZtALXEeA1gfOakPIYV/ecMPec9PCcDHWfiHedyHKbLHaeqHKeeOQ8Pur09L19x2e71m/2HYA8CkImuMLGJcMmVEMnTEMnXUMnyaGTCeSJzJCJoqCJmqCJzsCJF4HPZ/wff/F79N2vE1BGQfz4NtH4iR0JE8bxk87xE0HxExTKRCZloihuoiZmoi167EXM0Ieovs8Rj39E9YGMUZA5sU04a0Ipc8KQOuGUORGUNRFLHcvMHC+ijtekj7enj79IH5xNffo5uft7cg8oGgdFE9srUDhBKp4wKJ5wKJkILJ6ILhqjFk8WFo5XF463FYyPFYzO5vWvXXj648JTUDEKqia28dWOy9eO61VP2FeNB9yciK4ZS68dL7w5fvPmZHv15Hj1+GzVwGrFs+8Vz8DDUdA8DponcC3jcs3jui3jDi0TezsmotvHjreNF7aPV7ePd3RMjrdPzrUOf20e+tk8AAbGwOD4NvTguPTguM7QuO3QuP/QRNTo2PGR7Z8zUfVisuPF5OjoxNzw2PrIGHtkDMyOgrl/Sc4Na86NWs+P+M6PRC6Mpc6O5c2PVS2Ot8+Pjc5N0GgvWcuvf318DVYHkbXhfwivDamuj1hujO5ZHz3MeJG0PnaBMV6xPta6PjbydXx+Y3yD9Ya9+QZhj/2PF9tLZI8YskdcOWP72S/iOeO57LFrv0abt16MbI3Ps8dYv1+yOa8AmESDKSEwJQveaIApEzDlBL/xg6YOQ2+SoalcaOoKNPUAmhqF3ryEumeh5k9QM0DPoNE0PJomj6Zpo2hWCM0DppEhWhy0QIUWCqCFCmihA5p/Bc2+g57RoEdrUAcQmkHhaXjCkjx+SRtPs8TTPARowXy0eBwtA0crwCze4F7s4lp4hZ6dQfcvg8fr20fkZhB5mhCRJi9P0ybSLOVoXnK0EBlavBSNKkkrkqBVi9PaxRZfis3PiQ5/FnnGwvcCjVlEk8anTZPTpmlp0Sy0aJ5atDANGkWVlqlKK1SlVavQ2lRoL1UWZneMflZ6zlJ4AsxmEQsaj8WitCVNw5JmaUX3sKCHmdMTTOmZJvRCI3q1Eb3diD5hSJvdNfpl18A3/X7EfQ7xoHF7Lkp60NQ8aWZedHcPOtmNnuBGz3alFznTa53oLU70cUfanMPLz/YD3+2GkOA5JIS2TTSUphJGMwmjuYXSyaF0CpmWRaYXBdFrAujtAfThANpCwJsvfi+++40isfNIAm0bIYGmTKEZUmhOFFowhU6Jp2fG04sp9OpYems0bSSWvhA9vRo5/iNyEqHOI5m0bYJUGolKM8ikOWTSgrPosVRaVtZSEZVWk0FrO04bPb5EOz67mvLyR8pLpHgBKVrcxldAky+i6RctORTTgkroscU0avFSQQG9poDelk8byacv5s2sX5j6eeENUrWA1NK2YaoX5aoX9WqX7GtogbX06Bra8RpaQS29ppbeXksfqaHTaubXK9/9qHiDtC4gbYtIKw3VtijduqjdRrPvoO/toEW30Y930Ao66NXt9M5HS6NtS/Q2OqNlZqt5BulfQAYXkYG/SY4sag/TbIdp/iO0qGF62gg9f5RePUrvGF0aG1uijdGZQ3O/hj4g7xeRucV/VmxmUeMDzfoDze8DPXKeljJPy5unVS/QOhaXxhaXFhfpzPlF9jwNWZ1D1v6FX5tT21i0YizuYSweYdJSGIsXmPRKFr2ZRR9l0ReZS5ubHznfPyLshX/9mt9eInvBkLPoxlncz1lM5NBzf9Ov/aY/+L00xFlY4Cxu/l7i/P6IIIsIsiKILMsiy6rIkimy5AJWAqCVCGglCfp4Dvp4Dfp0B/o4AK3QoJVFaHgNeo4gqwjCEEIYRIShhTAsAMMNMEIhRjy0ngWtF0DrFdB6M7Q2Dq1+hpZWoGEGNIAIfEGEGIJCDKIQQ1OAYcHPcOdjhOIYFG5GJtdGPnqjCrXRimyMg9XPYGkZGvz7iNwqQmTwExlyRKamHNNKjukpwyBLMeIlGFRxRqE4o0qU0SrKmBBd/yyy+okw/k1oHNFYQzQZvJoMGS2mpibTXJPpocEM12AmqDIzVJj5yowqZWarMnNMifFRaeMz6dV3hQnEYh2xZGAsGVIWDHULppk508OcGWrGjDdhZpowC42YVYaMNkPm8C7G510bq/pTP/SnEPc1xIOBeDLEPBhqngxTd6a7OzPMnZngxsx0ZRY4MasdGe2OzBFH5orjxqrdux/2b5GQdSSYsU2YzFAOZRiTmS5kZnAIkxLCzAphFgQyqwOYbQHMwQDm0l7Guv/cT//3CGUdSWAg8Qz+uA2FeIZ+PNMpnhmUwIyjsDIprGIKqyaW1RrDHIlh0WKYa1ELW5HzCHUdyWJs48lkyGcx9DOYjlRmUCYzLpOVkcEszmDVZLBa05gjaSx6GmM9dWErjYbkryMFjG3oAoZs0YZuEcOhiLm3mBlTxMwoZBUWsmoKWW35rJE8Fj2PtXFhZStvGanaQG4ykFrG9krVMLRrGPY1TP9aZkwNM/0mq7CWVXOT1VbNGqliLVaxGJWftio/Iq0bf2thbK9YG0OzhWHbxvBtY0S2MtPamXntrJoO1qMO1mg7a7GVtdHy+VfLF2RwAxli/G1wQ2RgQ32EYTXM8B1hRgwzU0aYeaOsqhFW+whrdHRzYYTFHFlnD68jM9s2/iE0w1B9v2HxgblnlhExz0xZZF1YYFUssNoXWaOLm4uLLNYCg7PAQD6vI182/sH7ZUN5dcN0leG9xjjEYCYxmOcYzBtMVguLNczaXNzcZLFYHCYT2fr6t1//kv61ZsBed+VshHPW4znMXA7rKod1j8Ma/M2a+81i/Rfrv/5rE0E2EITFh7CkEJYKwjJGWC5gMwDajIY2k6DNM9DmVejbHejbU2hzHmIxoI9r0DiC/EQQNj/ClkXYmgjbErBdwa9g6BcF2qJCWxegrUpo6z609QL6+Qn6zoQWGdBLhO8Hwsfm42PL8LE1edgWuF/uGDYZ/YsCfh0HW/nwVgW01QJtjUJb20cY0MLfR6S2EBk2ToYtI8PWkGabS7PdpX6RxX/Fif7KFP1VIMKuEWa34dnDQltLglvf+D9945tGNLYQzV9cmmwpTba6OsdCneOhzglTY8fvZGcqcwqU2NWK7FZF9giJvaSw9YP49QdxDjHfQszZ28TM2CrmbDMzjrsZh2zKjjfmUI04hbs4VQbsNgPOiD57SZ+9pffth84C4raFuLMRDzbBna3szjZx47i4csiunAQXTqYzp8ieU23PbrfnDNlxaHbsLdvNLZsVhPwLCWEjwWyBUDaJzDYgc5zInJAQTlwQJyuEUxjAqfbntPpzhv05C/7sLf9fW34rSNwWQmFvQ8WyZeLYehSOQwInIJ4TG8ehxnGK4ji1MZzWSM5IJIcWyfkZ+Wsr8iNC/YVksP8hReVoUzn2VE4AlRNL5aSncwrTOdXHOa2pnJFUzlwK53vKr62UNST/F1LERgo52ytayFYvZtsWc/yKONEFnOMFnIICTnUBpy2fM5rHmb/A+ZnH3jq3jlT9Qmo5SBV7e4VqOapVbMtqjm81J6Kak1rNya/h1NzktFVxRio5C5WczUr2rxsspOUX0sxGWjhIC5u3haPcyjZr4exu5xxq4SS3ci60caraOO3tv0dafy+0cL61cH61fEMGfiEj7L8N/Y00yDEZ4niOcA6OcBKHOedGOddHOC0jv0dGfi8Mc1jDHM7wFjLzC5lh/2uWIzPDNpzjuM1x9i1yEhY4ufOcawuch4u/hxd/Lyz83pz/zZn/haxtY/+H2CpHd43jvMYJY3Di1jmnGZwrLM49FmeQ9Xt+8+9g/ov5G/nJRn5y/gP3k6O6xbFlc4LYnMhfnJzfvy/9/t30+/fz379nfv/ePrH9+T8=")
  static let flashGlowCubeData: Data? = decodeCube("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")

  static func decodeCube(_ b64: String, n: Int = 17) -> Data? {
    guard let comp = Data(base64Encoded: b64),
      let raw = try? (comp as NSData).decompressed(using: .zlib) as Data
    else { return nil }
    let bytes = [UInt8](raw)
    let count = n * n * n
    guard bytes.count == count * 3 else { return nil }
    var floats = [Float](repeating: 1.0, count: count * 4)
    for i in 0..<count {
      floats[i * 4] = Float(bytes[i * 3]) / 255.0
      floats[i * 4 + 1] = Float(bytes[i * 3 + 1]) / 255.0
      floats[i * 4 + 2] = Float(bytes[i * 3 + 2]) / 255.0
    }
    return floats.withUnsafeBufferPointer { Data(buffer: $0) }
  }

  static func applyCube(_ ci: CIImage, data: Data?, alpha: Double, n: Int = 17) -> CIImage {
    guard alpha > 0.001, let data = data, let f = CIFilter(name: "CIColorCubeWithColorSpace") else {
      return ci
    }
    f.setValue(ci, forKey: kCIInputImageKey)
    f.setValue(n, forKey: "inputCubeDimension")
    f.setValue(data, forKey: "inputCubeData")
    f.setValue(sRGB, forKey: "inputColorSpace")
    guard let out = f.outputImage else { return ci }
    if alpha >= 0.999 { return out }
    let w = CIImage(color: CIColor(red: alpha, green: alpha, blue: alpha)).cropped(to: ci.extent)
    return out.applyingFilter(
      "CIBlendWithRedMask",
      parameters: [kCIInputBackgroundImageKey: ci, kCIInputMaskImageKey: w])
  }

  static func number(_ v: Any?) -> Double { (v as? NSNumber)?.doubleValue ?? 0 }

  /// Region looks (Ricoh-style): full adjustment sets for the background, the person and their skin.
  struct Regions {
    let person: [String: Any]
    let background: [String: Any]
    let skin: [String: Any]?

    init?(_ args: [String: Any]) {
      guard let p = args["subject"] as? [String: Any], let b = args["background"] as? [String: Any] else {
        return nil
      }
      person = p
      background = b
      skin = args["skin"] as? [String: Any]
    }
  }

  /// Measured regional luminance stats (0..1) so adaptive looks adjust per photo.
  struct Stats {
    let faceMeanY: Double
    let faceWarmth: Double
    let lipMeanY: Double
    let skinMeanY: Double
    let personMeanY: Double
    let bgMeanY: Double
    let bgHighFrac: Double
    let bgDarkFrac: Double
  }

  /// Where the person, their soft fill-flash envelope, their skin, cheeks, and lips are, from one detection.
  struct Masks {
    let person: CIImage
    let flash: CIImage
    let skin: CIImage
    let lips: CIImage
    let cheeks: CIImage
    let size: CGSize
    let stats: Stats

    /// Masks over `extent`, with guided-filtered tight person edge and soft fill-flash falloff.
    func scaled(to extent: CGRect) -> (person: CIImage, flash: CIImage, skin: CIImage, lips: CIImage, cheeks: CIImage) {
      let t = CGAffineTransform(translationX: extent.minX, y: extent.minY)
        .scaledBy(x: extent.width / size.width, y: extent.height / size.height)
      let side = Double(max(extent.width, extent.height))
      func fit(_ m: CIImage, _ feather: Double) -> CIImage {
        let scaled = m.transformed(by: t).clampedToExtent()
        return (feather > 0.0001 ? scaled.applyingGaussianBlur(sigma: side * feather) : scaled).cropped(to: extent)
      }
      return (fit(person, 0.0006), fit(flash, 0.014), fit(skin, 0.0032), fit(lips, 0.0022), fit(cheeks, 0.005))
    }
  }

  /// Detects, on an upright photo, the person (Vision person segmentation, accurate) and all of
  /// their skin (face, neck, ears, hands, arms, legs): the person's own skin colour is sampled on
  /// their face (Vision face landmarks), then every pixel inside the person with that colour is
  /// skin. Nothing outside the person can be selected; hair, glasses and clothes differ in colour.
  /// Without a visible face, a general skin colour is used. Nil without a person.
  @available(iOS 15, macOS 12, *)
  static func detect(_ up: CIImage, context: CIContext, maxSide: CGFloat = 1024) -> Masks? {
    let e = up.extent
    let s = min(1, maxSide / max(e.width, e.height))
    let w = Int((e.width * s).rounded())
    let h = Int((e.height * s).rounded())
    let small = up.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
      .transformed(by: CGAffineTransform(scaleX: CGFloat(w) / e.width, y: CGFloat(h) / e.height))
    guard w > 8, h > 8,
      let cg = context.createCGImage(
        small, from: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBA8, colorSpace: sRGB)
    else { return nil }

    // The photo's pixels, top row first (the same order as Vision's mask).
    var px = [UInt8](repeating: 0, count: w * h * 4)
    let drawn = px.withUnsafeMutableBytes { buf -> Bool in
      guard let c = CGContext(
        data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: sRGB,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return false }
      c.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
      return true
    }
    guard drawn else { return nil }

    let request = VNGeneratePersonSegmentationRequest()
    request.qualityLevel = .accurate
    request.outputPixelFormat = kCVPixelFormatType_OneComponent8
    let faces = VNDetectFaceLandmarksRequest()
    try? VNImageRequestHandler(cgImage: cg, orientation: .up).perform([request, faces])
    guard let buf = request.results?.first?.pixelBuffer else { return nil }
    var person = [UInt8](repeating: 0, count: w * h)
    var found = false
    CVPixelBufferLockBaseAddress(buf, .readOnly)
    if let base = CVPixelBufferGetBaseAddress(buf)?.assumingMemoryBound(to: UInt8.self) {
      let bw = CVPixelBufferGetWidth(buf)
      let bh = CVPixelBufferGetHeight(buf)
      let stride = CVPixelBufferGetBytesPerRow(buf)
      for y in 0..<h {
        let row = min(bh - 1, y * bh / h) * stride
        for x in 0..<w {
          let v = base[row + min(bw - 1, x * bw / w)]
          person[y * w + x] = v
          if v > 127 { found = true }
        }
      }
    }
    CVPixelBufferUnlockBaseAddress(buf, .readOnly)
    guard found else { return nil }

    // Edge-align the coarse Vision person mask to actual photo luminance edges via Guided Filtering
    // so bright sky/wall borders around hair and clothes drop cleanly to 0 (eliminating white halos).
    var guideY = [Double](repeating: 0, count: w * h)
    var personD = [Double](repeating: 0, count: w * h)
    for i in 0..<(w * h) {
      guideY[i] = (0.299 * Double(px[i * 4]) + 0.587 * Double(px[i * 4 + 1]) + 0.114 * Double(px[i * 4 + 2])) / 255.0
      personD[i] = Double(person[i]) / 255.0
    }
    let guidedPerson = guidedFilter(guide: guideY, src: personD, w, h, radius: max(4, Int(Double(max(w, h)) * 0.006)), eps: 0.0035)
    for i in 0..<(w * h) {
      // Tighten soft border: drop residual background bleed below ~0.12 while preserving solid interior.
      let v = min(1.0, max(0.0, (guidedPerson[i] - 0.10) / 0.85))
      person[i] = UInt8((v * 255.0).rounded())
    }

    // The face + lower chin/jaw as a filled shape so shadowed chin skin stays covered smoothly.
    // Vision's points have a bottom-left origin, as has this bitmap context (first row = top).
    var faceArea = [UInt8](repeating: 0, count: w * h)
    var eyeOrHairExclude = [UInt8](repeating: 0, count: w * h)
    faceArea.withUnsafeMutableBytes { buf in
      guard let c = CGContext(
        data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
      else { return }
      c.setFillColor(gray: 1, alpha: 1)
      let size = CGSize(width: w, height: h)
      for face in faces.results ?? [] {
        let b = VNImageRectForNormalizedRect(face.boundingBox, w, h)
        var points = face.landmarks?.allPoints?.pointsInImage(imageSize: size) ?? []
        points += [
          CGPoint(x: b.minX, y: b.maxY + b.height * 0.15), CGPoint(x: b.maxX, y: b.maxY + b.height * 0.15),
          CGPoint(x: b.minX + b.width * 0.12, y: b.minY - b.height * 0.14),
          CGPoint(x: b.maxX - b.width * 0.12, y: b.minY - b.height * 0.14),
        ]
        let hull = convexHull(points)
        guard hull.count >= 3 else { continue }
        let path = CGMutablePath()
        path.addLines(between: hull)
        path.closeSubpath()
        c.addPath(path)
        c.fillPath()
      }
    }
    // Keep eyes & eyebrows out of skin lightening; separate outerLips so lips stay naturally rosy
    // instead of getting bleached by the skin tone curve.
    var lipPoly = [UInt8](repeating: 0, count: w * h)
    eyeOrHairExclude.withUnsafeMutableBytes { buf in
      guard let c = CGContext(
        data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
      else { return }
      c.setFillColor(gray: 1, alpha: 1)
      let size = CGSize(width: w, height: h)
      for face in faces.results ?? [] {
        for region in [face.landmarks?.leftEye, face.landmarks?.rightEye, face.landmarks?.leftEyebrow, face.landmarks?.rightEyebrow, face.landmarks?.innerLips] {
          guard let pts = region?.pointsInImage(imageSize: size), pts.count >= 3 else { continue }
          let hull = convexHull(pts)
          guard hull.count >= 3 else { continue }
          let path = CGMutablePath()
          path.addLines(between: hull)
          path.closeSubpath()
          c.addPath(path)
          c.fillPath()
        }
      }
    }
    lipPoly.withUnsafeMutableBytes { buf in
      guard let c = CGContext(
        data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
      else { return }
      c.setFillColor(gray: 1, alpha: 1)
      let size = CGSize(width: w, height: h)
      for face in faces.results ?? [] {
        guard let pts = face.landmarks?.outerLips?.pointsInImage(imageSize: size), pts.count >= 3 else { continue }
        let path = CGMutablePath()
        path.addLines(between: pts)
        path.closeSubpath()
        c.addPath(path)
        c.fillPath()
      }
    }

    // Pixel i as lightness plus chromaticity (r, g = each channel's share of the total): the colour
    // regardless of light and shade, which also tells pale beige cloth from skin of the same hue.
    func chroma(_ i: Int) -> (y: Double, r: Double, g: Double, rb: Double) {
      let r = Double(px[i * 4]), g = Double(px[i * 4 + 1]), b = Double(px[i * 4 + 2])
      let sum = max(r + g + b, 1)
      return (0.299 * r + 0.587 * g + 0.114 * b, r / sum, g / sum, (r - b) / 255.0)
    }
    // A general skin colour: picks clean samples on the face (not eyes, brows, glasses, hair) and
    // stands in when no face is visible.
    func generic(_ r: Double, _ g: Double) -> Double {
      exp(-(pow((r - 0.43) / 0.055, 2) + pow((g - 0.315) / 0.024, 2)) / 2)
    }

    // This person's skin colour: mean and spread (covariance) of the clean face samples.
    var n = 0.0, mr = 0.0, mg = 0.0, srr = 0.0, sgg = 0.0, srg = 0.0
    var faceY = 0.0, faceRB = 0.0
    for i in 0..<(w * h) where faceArea[i] > 0 && eyeOrHairExclude[i] == 0 && person[i] > 127 {
      let c = chroma(i)
      guard c.y > 42, generic(c.r, c.g) > 0.25 else { continue }
      n += 1
      mr += c.r
      mg += c.g
      srr += c.r * c.r
      sgg += c.g * c.g
      srg += c.r * c.g
      faceY += c.y / 255.0
      faceRB += c.rb
    }
    var model = (r: 0.43, g: 0.315, vrr: 0.036 * 0.036, vgg: 0.018 * 0.018, vrg: 0.0) // general skin
    if n >= 50 {
      let (r, g) = (mr / n, mg / n)
      // Tighter spread outside the face so brown hair and striped shirts aren't mistaken for skin.
      let vr = min(0.025 * 0.025, max(0.010 * 0.010, srr / n - r * r))
      let vg = min(0.014 * 0.014, max(0.005 * 0.005, sgg / n - g * g))
      let corr = max(-0.88, min(0.88, (srg / n - r * g) / (vr * vg).squareRoot()))
      model = (r, g, vr, vg, corr * (vr * vg).squareRoot())
    }
    let det = model.vrr * model.vgg - model.vrg * model.vrg
    let measuredFaceY = n >= 30 ? faceY / n : 0.45
    let measuredFaceRB = n >= 30 ? faceRB / n : 0.22

    // Skin = inside person × close to sampled face colour. Inside the face/chin zone we forgive deep
    // chin/jaw shadows (`y > 18`, wider distance) so the jawline/chin smooths cleanly without dark bites.
    // Outside the face zone (neck/arms/legs) we use tighter colour/luma bounds to skip hair & clothes.
    var raw = [Double](repeating: 0, count: w * h)
    for i in 0..<(w * h) where person[i] > 0 {
      if eyeOrHairExclude[i] > 0 { continue }
      let inFace = faceArea[i] > 0
      let c = chroma(i)
      let cb = 1.0 - c.r - c.g
      let dr = c.r - model.r, dg = c.g - model.g
      let d2 = (model.vgg * dr * dr - 2 * model.vrg * dr * dg + model.vrr * dg * dg) / det
      if inFace {
        // Keep dark neutral sunglasses frames/nostrils/lash-edges out, while retaining warm dark chin shadows.
        if c.y < 52 && (c.r - c.g) < 0.015 { continue }
        // Skin keeps green above blue even in shadow; mauve/purple cloth (hijab) doesn't.
        guard c.y > 18, c.r > c.g + 0.004, c.r > cb + 0.008, c.g > cb + 0.006 else { continue }
        let like = min(1, max(0, (18.0 - d2) / 6.0))
        let lit = min(1, max(0.75, (c.y - 16) / 24))
        raw[i] = like * lit
      } else {
        let minBodyY = max(48.0, measuredFaceY * 255.0 * 0.56)
        guard c.y > minBodyY, c.r > c.g + 0.022, c.r > cb + 0.038 else { continue }
        let like = min(1, max(0, (9.0 - d2) / 4.0))
        let lit = min(1, max(0, (c.y - minBodyY) / 24))
        raw[i] = like * lit
      }
    }
    // Clean-up: drop isolated specks (cloth texture that happens to match) and fill small chin/pore holes,
    // keeping solid skin (face, chin, neck, hands): average over a small window, then a soft threshold.
    let avg = boxBlur(raw, w, h, radius: max(2, Int(Double(max(w, h)) * 0.006)))
    var skin = [UInt8](repeating: 0, count: w * h)
    var skinY = 0.0, skinN = 0.0
    var pY = 0.0, pN = 0.0
    var bgY = 0.0, bgN = 0.0, bgHi = 0.0, bgDk = 0.0
    var lipsMask = [UInt8](repeating: 0, count: w * h)
    var lipY = 0.0, lipN = 0.0
    for i in 0..<(w * h) {
      let y = (0.299 * Double(px[i * 4]) + 0.587 * Double(px[i * 4 + 1]) + 0.114 * Double(px[i * 4 + 2])) / 255.0
      if lipPoly[i] > 0 && eyeOrHairExclude[i] == 0 && person[i] > 127 {
        let c = chroma(i)
        // Skip white teeth (`r` ≈ `g`) and dark mouth interior; keep real lip pigment.
        if c.y > 22 && c.r > c.g + 0.025 {
          lipsMask[i] = min(lipPoly[i], person[i])
          lipY += y; lipN += 1
        }
      }
      if person[i] > 0 {
        let lo = faceArea[i] > 0 ? 0.22 : 0.36
        let t = min(1, max(0, (avg[i] - lo) / 0.28))
        let lipCut = 1.0 - Double(lipsMask[i]) / 255.0
        let sv = UInt8(Double(person[i]) * t * t * (3 - 2 * t) * lipCut) // smoothstep minus lips
        skin[i] = sv
        if sv > 127 {
          skinY += y; skinN += 1
        } else if person[i] > 127 && lipsMask[i] < 128 {
          pY += y; pN += 1
        }
      } else {
        bgY += y; bgN += 1
        if y > 0.88 { bgHi += 1 }
        if y < 0.20 { bgDk += 1 }
      }
    }
    let stats = Stats(
      faceMeanY: n >= 30 ? measuredFaceY : (skinN > 0 ? skinY / skinN : 0.45),
      faceWarmth: measuredFaceRB,
      lipMeanY: lipN > 0 ? lipY / lipN : 0.42,
      skinMeanY: skinN > 0 ? skinY / skinN : 0.45,
      personMeanY: pN > 0 ? pY / pN : 0.30,
      bgMeanY: bgN > 0 ? bgY / bgN : 0.50,
      bgHighFrac: bgN > 0 ? bgHi / bgN : 0.0,
      bgDarkFrac: bgN > 0 ? bgDk / bgN : 0.0
    )

    func image(_ v: [UInt8]) -> CIImage {
      var rgba = [UInt8](repeating: 255, count: w * h * 4)
      for i in 0..<(w * h) {
        rgba[i * 4] = v[i]
        rgba[i * 4 + 1] = v[i]
        rgba[i * 4 + 2] = v[i]
      }
      // No colour space: the weights stay linear, as blend factors should.
      return CIImage(
        bitmapData: Data(rgba), bytesPerRow: w * 4, size: CGSize(width: w, height: h), format: .RGBA8,
        colorSpace: nil)
    }
    // Soft inner flash envelope centered smoothly around the detected face + upper subject so lighting
    // feels like gentle portrait fill-flash rather than a pasted cutout.
    var flashMask = [UInt8](repeating: 0, count: w * h)
    let fRects = (faces.results ?? []).map { $0.boundingBox }
    if !fRects.isEmpty {
      softOvalsD(&flashMask, w, h, fRects, grow: 2.3)
    } else {
      flashMask = person
    }
    var cheeksMask = [UInt8](repeating: 0, count: w * h)
    softCheeks(&cheeksMask, w, h, faces.results ?? [])
    return Masks(
      person: image(person), flash: image(flashMask), skin: image(skin), lips: image(lipsMask),
      cheeks: image(cheeksMask), size: CGSize(width: w, height: h), stats: stats)
  }

  /// Fast O(N) Guided Filter (He et al.) aligning `src` mask boundaries to `guide` image luminance edges.
  static func guidedFilter(guide: [Double], src: [Double], _ w: Int, _ h: Int, radius r: Int, eps: Double) -> [Double] {
    let n = w * h
    var ii = [Double](repeating: 0, count: n)
    var ip = [Double](repeating: 0, count: n)
    for k in 0..<n {
      ii[k] = guide[k] * guide[k]
      ip[k] = guide[k] * src[k]
    }
    let meanI = boxBlur(guide, w, h, radius: r)
    let meanP = boxBlur(src, w, h, radius: r)
    let meanII = boxBlur(ii, w, h, radius: r)
    let meanIP = boxBlur(ip, w, h, radius: r)
    var a = [Double](repeating: 0, count: n)
    var b = [Double](repeating: 0, count: n)
    for k in 0..<n {
      let varI = max(0, meanII[k] - meanI[k] * meanI[k])
      let covIP = meanIP[k] - meanI[k] * meanP[k]
      let ak = covIP / (varI + eps)
      a[k] = ak
      b[k] = meanP[k] - ak * meanI[k]
    }
    let meanA = boxBlur(a, w, h, radius: r)
    let meanB = boxBlur(b, w, h, radius: r)
    var out = [Double](repeating: 0, count: n)
    for k in 0..<n {
      out[k] = min(1, max(0, meanA[k] * guide[k] + meanB[k]))
    }
    return out
  }

  /// Soft white radial falloff centered around each normalized Vision face rect (origin bottom-left).
  private static func softOvalsD(_ bytes: inout [UInt8], _ w: Int, _ h: Int, _ rects: [CGRect], grow: CGFloat) {
    let gray = CGColorSpaceCreateDeviceGray()
    let colors = [CGColor(gray: 1, alpha: 1), CGColor(gray: 1, alpha: 0.75), CGColor(gray: 1, alpha: 0)] as CFArray
    guard let gradient = CGGradient(colorsSpace: gray, colors: colors, locations: [0, 0.35, 1]) else { return }
    bytes.withUnsafeMutableBytes { p in
      guard let ctx = CGContext(
        data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
        space: gray, bitmapInfo: CGImageAlphaInfo.none.rawValue)
      else { return }
      for r in rects {
        let c = CGPoint(x: r.midX * CGFloat(w), y: r.midY * CGFloat(h))
        let radius = max(r.width * CGFloat(w), r.height * CGFloat(h)) * grow
        ctx.drawRadialGradient(gradient, startCenter: c, startRadius: 0, endCenter: c, endRadius: radius, options: [])
      }
    }
  }

  /// Soft radial blush ovals below the outer eyes beside the nose for subtle natural cheek warmth.
  private static func softCheeks(_ bytes: inout [UInt8], _ w: Int, _ h: Int, _ faces: [VNFaceObservation]) {
    let size = CGSize(width: w, height: h)
    let gray = CGColorSpaceCreateDeviceGray()
    let colors = [CGColor(gray: 1, alpha: 1), CGColor(gray: 1, alpha: 0.45), CGColor(gray: 1, alpha: 0)] as CFArray
    guard let gradient = CGGradient(colorsSpace: gray, colors: colors, locations: [0, 0.45, 1]) else { return }
    bytes.withUnsafeMutableBytes { p in
      guard let ctx = CGContext(
        data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
        space: gray, bitmapInfo: CGImageAlphaInfo.none.rawValue)
      else { return }
      func mid(_ pts: [CGPoint]?) -> CGPoint? {
        guard let pts = pts, !pts.isEmpty else { return nil }
        return CGPoint(
          x: pts.reduce(0.0) { $0 + $1.x } / CGFloat(pts.count),
          y: pts.reduce(0.0) { $0 + $1.y } / CGFloat(pts.count))
      }
      for face in faces {
        let fw = face.boundingBox.width * CGFloat(w)
        guard fw > CGFloat(w) * 0.08 else { continue }
        guard let le = mid(face.landmarks?.leftEye?.pointsInImage(imageSize: size)),
          let re = mid(face.landmarks?.rightEye?.pointsInImage(imageSize: size)),
          let nose = mid(face.landmarks?.nose?.pointsInImage(imageSize: size))
        else { continue }
        let dy = abs(nose.y - (le.y + re.y) * 0.5) * 0.90
        let radius = fw * 0.145
        for c in [CGPoint(x: le.x - fw * 0.04, y: le.y - dy), CGPoint(x: re.x + fw * 0.04, y: re.y - dy)] {
          ctx.drawRadialGradient(gradient, startCenter: c, startRadius: 0, endCenter: c, endRadius: radius, options: [])
        }
      }
    }
  }

  /// Mean over a (2·radius+1)² window, by two passes of running sums; edges use the pixels there.
  static func boxBlur(_ v: [Double], _ w: Int, _ h: Int, radius r: Int) -> [Double] {
    func pass(_ src: [Double], count: Int, lines: Int, at: (Int, Int) -> Int) -> [Double] {
      var out = [Double](repeating: 0, count: src.count)
      for line in 0..<lines {
        var sum = 0.0
        var n = 0
        for k in 0..<min(r, count) {
          sum += src[at(line, k)]
          n += 1
        }
        for k in 0..<count {
          if k + r < count {
            sum += src[at(line, k + r)]
            n += 1
          }
          if k - r - 1 >= 0 {
            sum -= src[at(line, k - r - 1)]
            n -= 1
          }
          out[at(line, k)] = sum / Double(n)
        }
      }
      return out
    }
    let rows = pass(v, count: w, lines: h) { y, x in y * w + x }
    return pass(rows, count: h, lines: w) { x, y in y * w + x }
  }

  /// Convex hull (Andrew's monotone chain), counter-clockwise.
  static func convexHull(_ points: [CGPoint]) -> [CGPoint] {
    let p = points.sorted { $0.x == $1.x ? $0.y < $1.y : $0.x < $1.x }
    guard p.count > 2 else { return p }
    func cross(_ o: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
      (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
    }
    var lower: [CGPoint] = []
    for q in p {
      while lower.count >= 2 && cross(lower[lower.count - 2], lower[lower.count - 1], q) <= 0 { lower.removeLast() }
      lower.append(q)
    }
    var upper: [CGPoint] = []
    for q in p.reversed() {
      while upper.count >= 2 && cross(upper[upper.count - 2], upper[upper.count - 1], q) <= 0 { upper.removeLast() }
      upper.append(q)
    }
    return Array(lower.dropLast() + upper.dropLast())
  }

  /// Fast whole-image luminance stats when no person is detected.
  static func sceneStats(_ up: CIImage) -> Stats {
    let e = up.extent
    let s = min(1.0, 96.0 / max(e.width, e.height))
    let w = max(4, Int((e.width * s).rounded())), h = max(4, Int((e.height * s).rounded()))
    let small = up.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
      .transformed(by: CGAffineTransform(scaleX: CGFloat(w) / e.width, y: CGFloat(h) / e.height))
    let ctx = CIContext()
    guard let cg = ctx.createCGImage(small, from: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBA8, colorSpace: sRGB) else {
      return Stats(faceMeanY: 0.45, faceWarmth: 0.20, lipMeanY: 0.42, skinMeanY: 0.45, personMeanY: 0.35, bgMeanY: 0.50, bgHighFrac: 0.1, bgDarkFrac: 0.1)
    }
    var px = [UInt8](repeating: 0, count: w * h * 4)
    px.withUnsafeMutableBytes { buf in
      if let c = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
        c.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
      }
    }
    var sumY = 0.0, hi = 0.0, dk = 0.0
    let total = Double(w * h)
    for i in 0..<(w * h) {
      let y = (0.299 * Double(px[i * 4]) + 0.587 * Double(px[i * 4 + 1]) + 0.114 * Double(px[i * 4 + 2])) / 255.0
      sumY += y
      if y > 0.88 { hi += 1 }
      if y < 0.20 { dk += 1 }
    }
    let m = sumY / total
    return Stats(faceMeanY: m, faceWarmth: 0.20, lipMeanY: 0.42, skinMeanY: m, personMeanY: m, bgMeanY: m, bgHighFrac: hi / total, bgDarkFrac: dk / total)
  }

  /// Replaces a parameter set's curve LUT with a monotone piecewise-linear table interpolated from
  /// 5 control points `[y0, y25, y50, y75, y100]`.
  static func lutFrom5(_ pts: [Double]) -> Data {
    var out = [UInt8](repeating: 0, count: 256)
    for i in 0..<256 {
      let t = Double(i) / 255.0 * 4.0
      let seg = min(3, Int(t))
      let f = t - Double(seg)
      let y = pts[seg] + (pts[seg + 1] - pts[seg]) * f
      out[i] = UInt8(max(0, min(255, (y * 255.0).rounded())))
    }
    return Data(out)
  }

  /// Blends a parameter set's curve LUT toward identity (`amount` in `0...1.25`) or toward a custom
  /// target LUT, and shapes highlights gently.
  static func scaleCurve(_ p: [String: Any], amount: Double, whiteTarget: Double? = nil) -> [String: Any] {
    guard let lut = p["curveLut"] as? Data, lut.count == 256 else { return p }
    let bytes = [UInt8](lut)
    let k = max(0.0, min(1.25, amount))
    var out = [UInt8](repeating: 0, count: 256)
    for i in 0..<256 {
      var y = Double(i) + (Double(bytes[i]) - Double(i)) * k
      if let wt = whiteTarget, i > 192 {
        let t = Double(i - 192) / 63.0
        let baseHi = y
        let targetHi = Double(bytes[i]) * (wt / max(0.01, Double(bytes[255]) / 255.0))
        y = baseHi + (targetHi - baseHi) * t
      }
      out[i] = UInt8(max(0, min(255, y.rounded())))
    }
    var copy = p
    copy["curveLut"] = Data(out)
    return copy
  }

  /// Renders a look on an upright photo. With region looks and a detected person: the background
  /// look, then the person's, then their skin's, each blended through its mask. When `adaptive` is
  /// true, adapts skin tone (lifts underexposed/backlit faces to ~0.55; gently tones down
  /// already-bright faces instead of bleaching white) and scales background/outfit contrast.
  static func render(_ up: CIImage, _ base: [String: Any], regions: Regions?, masks: Masks?) -> CIImage {
    let e = up.extent
    let adaptive = (base["adaptive"] as? Bool) ?? false
    let strength = base["strength"] != nil ? number(base["strength"]) : 0.8
    let strengthRatio = base["strength"] != nil ? max(0.0, min(1.25, strength / 0.8)) : 1.0
    // Signature filters render their own look; Adjust changes made on top of them arrive as
    // `extra` (the difference from the filter's own settings) and are graded over the result.
    func withExtra(_ img: CIImage) -> CIImage {
      guard let extra = base["extra"] as? [String: Any] else { return img }
      return grade(img, extra).cropped(to: e)
    }
    if let model = base["lutModel"] as? String,
      ["ricoh", "film_flash", "g7x", "flash_glow"].contains(model)
    {
      return withExtra(renderProFilter(up, model: model, masks: masks, strength: strength))
    }
    if base["lutModel"] as? String == "aceng_flash" {
      return withExtra(renderAcengFlash(up, masks: masks, strength: strength))
    }
    if base["lutModel"] as? String == "dreamy" {
      return withExtra(renderDreamy(up, masks: masks, strength: strength))
    }
    guard let r = regions, let masks = masks else {
      if adaptive {
        let st = sceneStats(up)
        let bgScale = max(0.55, min(1.05, 0.62 + (st.bgMeanY - 0.22) * 0.7 - st.bgDarkFrac * 0.20))
        let wt = st.bgHighFrac > 0.12 ? 0.89 : 0.95
        let adapted = scaleCurve(base, amount: bgScale, whiteTarget: wt)
        return grade(up, adapted).cropped(to: e)
      }
      return grade(up, base).cropped(to: e)
    }
    let m = masks.scaled(to: e)
    let st = masks.stats
    var bgParams = r.background
    var personParams = r.person
    var skinParams = r.skin

    if adaptive {
      // Background: visible crisp S-curve contrast without darkening shadows black or dimming the scene.
      let bgScale = max(0.62, min(1.05, 0.86 + (st.bgMeanY - 0.30) * 0.25 - st.bgDarkFrac * 0.28))
      let bgWhite = st.bgHighFrac > 0.20 ? 0.925 : 0.965
      bgParams = scaleCurve(bgParams, amount: bgScale, whiteTarget: bgWhite)
      if st.bgDarkFrac > 0.25 {
        bgParams["shadows"] = number(bgParams["shadows"]) + min(0.14, st.bgDarkFrac * 0.18)
      }

      // Person clothes/hair: keep white point bounded so borders stay halo-free; lift bright outfits cleanly.
      if st.personMeanY > 0.34 {
        let lift = min(0.30, (st.personMeanY - 0.34) * 1.0) * strengthRatio
        personParams["curveLut"] = lutFrom5([0.0, 0.20, 0.48 + lift * 0.10, 0.77 + lift * 0.12, min(0.96, 0.93 + lift * 0.08)])
        personParams["brightness"] = number(personParams["brightness"]) + lift * 0.18
      } else {
        personParams = scaleCurve(personParams, amount: 0.92, whiteTarget: bgWhite * 0.985)
      }

      // Skin + fill-flash: visible natural fill-flash lift toward ~0.53..0.56 on dark/backlit faces,
      // and rich creamy rosy finish on already-bright faces instead of bleaching white.
      if var sk = skinParams {
        let skinRef = min(st.faceMeanY, st.skinMeanY * 1.04)
        let backlit = max(0.0, st.bgMeanY - skinRef - 0.10)
        let targetSkin = min(0.56, 0.52 + backlit * 0.12)
        if skinRef < targetSkin {
          let lift = min(1.02, max(0.0, (targetSkin - skinRef) / 0.155)) * strengthRatio
          let k = min(1.04, lift)
          sk["curveLut"] = lutFrom5([
            0.025 * k,
            0.25 + (0.465 - 0.25) * k,
            0.50 + (0.71 - 0.50) * k,
            0.75 + (0.865 - 0.75) * k,
            1.0 + (0.945 - 1.0) * k,
          ])
          let orangeExcess = min(1.0, max(0.0, (st.faceWarmth - 0.21) / 0.12))
          sk["temperature"] = 0.035 - 0.065 * orangeExcess * k
          sk["saturation"] = 0.03 - 0.04 * orangeExcess * k
          sk["tint"] = 0.07 + 0.025 * k
        } else {
          let tame = max(0.35, min(1.05, (st.faceMeanY - 0.49) / 0.11)) * min(1.08, strengthRatio)
          sk["curveLut"] = lutFrom5([
            0.0,
            0.25 - 0.030 * tame,
            0.50 - 0.056 * tame,
            0.75 - 0.070 * tame,
            0.96 - 0.065 * tame,
          ])
          sk["temperature"] = 0.04 * tame
          sk["saturation"] = 0.075 * tame
          sk["tint"] = 0.08 * tame
        }
        skinParams = sk
      }
    }

    var out = grade(up, bgParams)
    // Soft fill-flash illumination around face/upper body so light wraps cleanly without cutout seams.
    if adaptive && st.faceMeanY < 0.53 && strengthRatio > 0.05 {
      let flashAmt = min(1.0, (0.53 - st.faceMeanY) / 0.17) * min(1.05, strengthRatio)
      let flashParams: [String: Any] = [
        "shadows": 0.30 * flashAmt,
        "brightness": 0.09 * flashAmt,
        "temperature": 0.035 * flashAmt,
      ]
      out = blend(grade(out, flashParams), over: out, mask: m.flash)
    }
    out = blend(grade(smoothed(up, mask: m.person, amount: number(personParams["smooth"])), personParams), over: out, mask: m.person)
    if let sk = skinParams {
      out = blend(grade(smoothed(up, mask: m.skin, amount: number(sk["smooth"])), sk), over: out, mask: m.skin)
      if adaptive && strengthRatio > 0.05 {
        let s = min(1.05, strengthRatio) * 0.92
        let lipLut = st.lipMeanY < 0.44
          ? lutFrom5([0.008, 0.25 + 0.09 * s, 0.50 + 0.08 * s, 0.75 + 0.025 * s, 0.955])
          : lutFrom5([0.0, 0.25 - 0.03 * s, 0.50 - 0.05 * s, 0.75 - 0.06 * s, 0.93])
        let lipParams: [String: Any] = [
          "curveLut": lipLut,
          "temperature": 0.11 * s,
          "tint": 0.17 * s,
          "saturation": (st.lipMeanY < 0.44 ? 0.15 : 0.20) * s,
        ]
        out = blend(grade(up, lipParams), over: out, mask: m.lips)
      }
    }
    return out.cropped(to: e)
  }

  /// Unified Meitu Pro 3D LUT + zero-halo eroded-soft fill-flash pipeline for `ricoh` (506004417),
  /// `film_flash` (506004112: 4395 + HALO + soft grain), `g7x` (506004428: 4395 + HALO bloom), and
  /// `flash_glow` (506004421: 4393 airy bright glow).
  static func renderProFilter(_ up: CIImage, model: String, masks: Masks?, strength: Double) -> CIImage {
    let e = up.extent
    let sRatio = max(0.0, min(1.25, strength / 0.8))
    guard sRatio > 0.001 else { return up }
    let side = Double(max(e.width, e.height))
    let kCurve = min(1.12, sRatio)
    func scaledPts(_ pts: [Double]) -> [Double] {
      let id = [0.0, 0.25, 0.50, 0.75, 1.0]
      return zip(id, pts).map { max(0.0, min(1.0, $0 + ($1 - $0) * kCurve)) }
    }

    let isGlow = model == "flash_glow"
    let isG7x = model == "g7x"
    let isFilmFlash = model == "film_flash"
    let baseCube = (isG7x || isFilmFlash) ? g7xBaseCubeData : (isGlow ? flashGlowCubeData : ricohBaseCubeData)
    let skinCube = (isG7x || isFilmFlash) ? g7xSkinCubeData : (isGlow ? flashGlowCubeData : ricohSkinCubeData)
    let lutAlpha = min(0.92, (isGlow ? 0.72 : 0.78) * sRatio)

    func finishLook(_ img: CIImage) -> CIImage {
      var res = img
      if isG7x || isFilmFlash {
        // Meitu blurlight HALO: dreamy highlight bloom around bright speculars & flash edges.
        res = addBloom(res, radius: max(4.0, side * 0.008), intensity: (isG7x ? 0.22 : 0.18) * sRatio)
      }
      if isFilmFlash {
        // Meitu filter NOISE: subtle organic 35mm luma film grain.
        res = addFilmGrain(res, amount: 0.045 * sRatio)
      }
      return res.cropped(to: e)
    }

    guard let masks = masks else {
      let inSt = sceneStats(up)
      let graded = applyCube(up, data: baseCube, alpha: lutAlpha)
      if isGlow {
        return finishLook(grade(graded, [
          "curveLut": lutFrom5(scaledPts([0.005, 0.25, 0.52, 0.77, 0.98])),
          "clarity": 0.08 * sRatio,
        ]))
      }
      let night = inSt.bgDarkFrac > 0.42
      let toe = night ? 0.004 : 0.009
      let c3 = inSt.bgHighFrac > 0.20 ? 0.66 : (isG7x || isFilmFlash ? 0.63 : 0.59)
      let c4 = inSt.bgHighFrac > 0.20 ? 0.935 : (isG7x || isFilmFlash ? 0.955 : 0.915)
      return finishLook(grade(graded, [
        "curveLut": lutFrom5(scaledPts([toe, night ? 0.10 : (isG7x || isFilmFlash ? 0.17 : 0.155), isG7x || isFilmFlash ? 0.34 : 0.305, c3, c4])),
        "saturation": (isG7x ? 0.03 : (isFilmFlash ? -0.02 : -0.09)) * sRatio,
        "clarity": (isFilmFlash ? 0.06 : 0.12) * sRatio,
        "temperature": (isG7x ? 0.02 : -0.05) * sRatio,
      ]))
    }

    let m = masks.scaled(to: e)
    let st = masks.stats

    // Erode subject mask slightly inward and feather softly so fill never leaks past hair/hijab/cloth edges.
    let erodeR = max(2.0, min(7.0, side * 0.0042))
    let softSigma = max(4.0, side * 0.010)
    let erodedPerson = m.person
      .clampedToExtent()
      .applyingFilter("CIMorphologyMinimum", parameters: [kCIInputRadiusKey: erodeR])
      .applyingGaussianBlur(sigma: softSigma)
      .cropped(to: e)
    let smoothFlash = m.flash.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: erodedPerson])

    // 1. Background
    let bgLut = applyCube(up, data: baseCube, alpha: lutAlpha)
    var out: CIImage
    if isGlow {
      out = grade(bgLut, [
        "curveLut": lutFrom5(scaledPts([0.005, 0.24, 0.51, 0.76, 0.975])),
        "clarity": 0.08 * sRatio,
        "saturation": 0.02 * sRatio,
      ])
    } else {
      let night = st.bgDarkFrac > 0.46 && st.bgMeanY < 0.30
      let leafGuard = (!night && st.bgDarkFrac > 0.22) ? 0.008 : 0.0
      let bgToe = night ? 0.003 : 0.008 + leafGuard
      let brightScene = max(0.0, min(1.0, (st.bgMeanY - 0.50) / 0.24))
      let c1Base = (isG7x || isFilmFlash) ? 0.170 : 0.155
      let c2Base = (isG7x || isFilmFlash) ? 0.355 : 0.320
      let c3Base = (isG7x || isFilmFlash) ? 0.650 : 0.605
      let c1 = night ? 0.095 : max(0.125, c1Base + leafGuard - 0.020 * brightScene)
      let c2 = max(0.275, c2Base - 0.035 * brightScene)
      let c3 = st.bgHighFrac > 0.22 ? 0.68 : max(0.565, c3Base - 0.030 * brightScene)
      let c4 = st.bgHighFrac > 0.22 ? 0.935 : ((isG7x || isFilmFlash) ? 0.955 : 0.912)
      out = grade(bgLut, [
        "curveLut": lutFrom5(scaledPts([bgToe, c1, c2, c3, c4])),
        "saturation": (isG7x ? 0.02 : (isFilmFlash ? -0.02 : -0.09)) * sRatio,
        "clarity": (isFilmFlash ? 0.06 : 0.12) * sRatio,
        "temperature": (isG7x ? 0.015 : -0.055) * sRatio,
      ])
    }

    // 2. Gentle fill on eroded-soft person core (smooth transition, zero bright rim)
    let flashNeed = max(0.20, min(1.0, (0.58 - st.faceMeanY) / 0.20 + 0.25)) * sRatio
    let personFill = applyCube(up, data: baseCube, alpha: lutAlpha * 0.68)
    let personGraded = grade(personFill, [
      "curveLut": lutFrom5([
        0.0,
        0.215 + 0.035 * flashNeed,
        0.470 + 0.055 * flashNeed,
        0.745 + 0.045 * flashNeed,
        isGlow ? 0.975 : 0.955,
      ]),
      "saturation": (isG7x ? 0.02 : -0.05) * sRatio,
      "clarity": (isFilmFlash ? 0.04 : 0.10) * sRatio,
    ])
    out = blend(personGraded, over: out, mask: smoothFlash)

    // 3. Skin
    let skinRef = min(st.faceMeanY, st.skinMeanY * 1.04)
    let targetSkin = min(isGlow ? 0.66 : 0.64, max(0.555, skinRef + 0.060 + max(0.0, 0.55 - skinRef) * 0.58))
    var skinSrc = smoothed(up, mask: m.skin, amount: (isFilmFlash || isGlow ? 0.40 : 0.36) * sRatio)
    skinSrc = applyCube(skinSrc, data: skinCube, alpha: min(1.0, lutAlpha * 0.86))
    let orangeExcess = min(1.0, max(0.0, (st.faceWarmth - 0.18) / 0.14))
    let skinLift = max(0.0, min(1.0, (targetSkin - skinRef) / 0.17)) * sRatio
    let hiRoll = skinRef > 0.60 ? min(0.04, (skinRef - 0.60) * 0.25) * sRatio : 0.0
    let skinTemp = isG7x ? (0.035 - 0.05 * orangeExcess) : (isFilmFlash ? (0.020 - 0.06 * orangeExcess) : (-0.008 - 0.075 * orangeExcess))
    skinSrc = grade(skinSrc, [
      "curveLut": lutFrom5([
        0.005 * skinLift,
        0.24 + 0.105 * skinLift,
        0.49 + 0.115 * skinLift,
        0.745 + 0.060 * skinLift,
        (isGlow ? 0.965 : 0.95) - hiRoll,
      ]),
      "temperature": skinTemp * sRatio,
      "tint": (0.046 + 0.012 * (1.0 - orangeExcess)) * sRatio,
      "saturation": ((isG7x ? 0.02 : -0.01) - 0.055 * orangeExcess) * sRatio,
      "clarity": 0.05 * sRatio,
    ])
    let softSkinMask = m.skin.clampedToExtent().applyingGaussianBlur(sigma: max(2.5, side * 0.003)).cropped(to: e)
    out = blend(skinSrc, over: out, mask: softSkinMask)

    // 4. Cheek blush makeup on balanced portraits
    if orangeExcess < 0.70 {
      let blushAlpha = 0.30 * (1.0 - orangeExcess * 0.6) * sRatio
      let cMask = m.cheeks
        .applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: softSkinMask])
        .applyingFilter("CIColorMatrix", parameters: [
          "inputRVector": CIVector(x: blushAlpha, y: 0, z: 0, w: 0),
          "inputGVector": CIVector(x: 0, y: blushAlpha, z: 0, w: 0),
          "inputBVector": CIVector(x: 0, y: 0, z: blushAlpha, w: 0),
          "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
        ])
      let blush = grade(out, [
        "temperature": 0.04 * sRatio,
        "tint": 0.14 * sRatio,
        "saturation": 0.13 * sRatio,
      ])
      out = blend(blush, over: out, mask: cMask)
    }

    // 5. Lips: natural rosy tint
    let lipLut = st.lipMeanY < 0.48
      ? lutFrom5([0.006, 0.25 + 0.05 * sRatio, 0.50 + 0.04 * sRatio, 0.75 + 0.015 * sRatio, 0.945])
      : lutFrom5([0.0, 0.25 - 0.02 * sRatio, 0.50 - 0.03 * sRatio, 0.75 - 0.04 * sRatio, 0.93])
    var lipImg = applyCube(up, data: skinCube, alpha: lutAlpha * 0.62)
    lipImg = grade(lipImg, [
      "curveLut": lipLut,
      "temperature": 0.06 * sRatio,
      "tint": 0.15 * sRatio,
      "saturation": (st.lipMeanY < 0.48 ? 0.13 : 0.17) * sRatio,
    ])
    out = blend(lipImg, over: out, mask: m.lips)
    return finishLook(out)
  }

  /// Aceng Flash: on-camera flash look. The person is lit (brighter, crisp, neutral white light that
  /// falls off from the face), the background goes a little darker and punchier, skin is lifted and
  /// softly smoothed. Every region blends through wide feathered masks so no cutout edge shows.
  static func renderAcengFlash(_ up: CIImage, masks: Masks?, strength: Double) -> CIImage {
    let e = up.extent
    let k = max(0.0, min(1.25, strength / 0.8))
    guard k > 0.001 else { return up }
    let side = Double(max(e.width, e.height))
    func curve(_ p: [Double]) -> Data {
      let id = [0.0, 0.25, 0.50, 0.75, 1.0]
      return lutFrom5(zip(id, p).map { max(0.0, min(1.0, $0 + ($1 - $0) * min(1.12, k))) })
    }
    // Background / whole photo: deeper mids and shadows, a touch more contrast, slight flash falloff.
    let bgParams: [String: Any] = [
      "curveLut": curve([0.0, 0.14, 0.35, 0.63, 0.94]),
      "saturation": 0.05 * k,
      "clarity": 0.10 * k,
      "vignette": 0.35 * k,
    ]
    guard let masks = masks else { return grade(up, bgParams).cropped(to: e) }
    let m = masks.scaled(to: e)
    let st = masks.stats
    var out = grade(up, bgParams)

    // Wide-feathered person mask, pulled in a little first so the lift never paints a bright rim
    // on the background around hair, hijab or shoulders.
    let softPerson = m.person.clampedToExtent()
      .applyingFilter("CIMorphologyMinimum", parameters: [kCIInputRadiusKey: max(2.0, side * 0.003)])
      .applyingGaussianBlur(sigma: max(5.0, side * 0.012))
      .cropped(to: e)
    // Flash light: strongest around the face, fading down the body.
    let flashMask = m.flash.applyingFilter("CIMaximumCompositing", parameters: [
      kCIInputBackgroundImageKey: m.person.applyingFilter("CIColorMatrix", parameters: [
        "inputRVector": CIVector(x: 0.55, y: 0, z: 0, w: 0),
        "inputGVector": CIVector(x: 0, y: 0.55, z: 0, w: 0),
        "inputBVector": CIVector(x: 0, y: 0, z: 0.55, w: 0),
        "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
      ]),
    ]).applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: softPerson])

    // Darker faces get more flash, already-bright ones just a clean pop.
    let need = max(0.65, min(1.0, (0.62 - st.faceMeanY) / 0.22 + 0.65))
    let lit = grade(up, [
      "curveLut": curve([0.0, 0.25 + 0.10 * need, 0.50 + 0.13 * need, 0.75 + 0.08 * need, 0.985]),
      "shadows": 0.12 * need * k,
      "saturation": 0.03 * k,
      "temperature": -0.02 * k, // flash is neutral-cool white
      "clarity": 0.16 * k,
    ])
    out = blend(lit, over: out, mask: flashMask)

    // Skin: a bit brighter, softly smoothed, kept rosy rather than grey.
    let skinRef = min(st.faceMeanY, st.skinMeanY * 1.04)
    let lift = max(0.55, min(1.0, (0.70 - skinRef) / 0.18)) * k
    var skin = smoothed(up, mask: m.skin, amount: 0.40 * k)
    skin = grade(skin, [
      "curveLut": lutFrom5([0.0, 0.25 + 0.10 * lift, 0.50 + 0.12 * lift, 0.75 + 0.07 * lift, 0.975]),
      "tint": 0.05 * k,
      "temperature": 0.01 * k,
      "saturation": -0.02 * k,
    ])
    let softSkin = m.skin.clampedToExtent().applyingGaussianBlur(sigma: max(3.0, side * 0.004)).cropped(to: e)
      .applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: softPerson])
    out = blend(skin, over: out, mask: softSkin)

    // Lips: keep their own colour, just a little fresher.
    out = blend(grade(up, ["tint": 0.10 * k, "saturation": 0.12 * k, "curveLut": lutFrom5([0.0, 0.27, 0.52, 0.76, 0.96])]), over: out, mask: m.lips)
    return out.cropped(to: e)
  }

  /// Dreamy: soft pastel daydream. Milky lifted blacks and compressed whites, a peach-pink cast
  /// (lavender in the shadows), blue skies turned lavender-pink, muted warm greens, then an Orton
  /// glow (a blurred, brightened copy screened over the photo) and gently smoothed skin. The colour
  /// part is one hand-built 3D LUT ([dreamyCube]); shaped after a user-supplied before/after.
  static func renderDreamy(_ up: CIImage, masks: Masks?, strength: Double) -> CIImage {
    let e = up.extent
    let k = max(0.0, min(1.25, strength / 0.8))
    guard k > 0.001 else { return up }
    let side = Double(max(e.width, e.height))
    var out = up
    if let masks {
      let m = masks.scaled(to: e)
      out = blend(smoothed(up, mask: m.skin, amount: 0.30 * k), over: up, mask: m.skin)
    }
    out = applyCube(out, data: dreamyCube, alpha: min(1.0, k), n: 33)
    // Orton glow: a wide blur, brightened, screened over the photo; plus a touch of soft focus.
    let blurred = out.clampedToExtent().applyingGaussianBlur(sigma: max(3.0, side * 0.012)).cropped(to: e)
    let glow = grade(blurred, ["curveLut": lutFrom5([0.0, 0.32, 0.64, 0.88, 1.0])])
    let screened = glow.applyingFilter("CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: out])
    out = mix(screened, over: out, amount: 0.34 * min(1.15, k))
    out = mix(blurred, over: out, amount: 0.10 * min(1.15, k))
    return out.cropped(to: e)
  }

  /// `top` over `bottom` at a constant opacity.
  static func mix(_ top: CIImage, over bottom: CIImage, amount: Double) -> CIImage {
    let a = max(0.0, min(1.0, amount))
    guard a > 0.001 else { return bottom }
    let w = CIImage(color: CIColor(red: a, green: a, blue: a)).cropped(to: bottom.extent)
    return blend(top, over: bottom, mask: w)
  }

  /// The Dreamy colour transform as a 33³ RGBA float cube (red fastest), built once.
  static let dreamyCube: Data = {
    let n = 33
    var cube = [Float](repeating: 1, count: n * n * n * 4)
    func smooth(_ a: Double, _ b: Double, _ x: Double) -> Double {
      let t = max(0, min(1, (x - a) / (b - a)))
      return t * t * (3 - 2 * t)
    }
    for bi in 0..<n {
      for gi in 0..<n {
        for ri in 0..<n {
          let r = Double(ri) / Double(n - 1), g = Double(gi) / Double(n - 1), b = Double(bi) / Double(n - 1)
          let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
          // Colour kept (the haze and glow make it pastel).
          var cr = (r - y) * 1.0, cg = (g - y) * 1.0, cb = (b - y) * 1.0
          // Blue (sky) towards lavender-pink; green towards a muted warm yellow-green.
          let blue = max(0, b - max(r, g)), green = max(0, g - max(r, b))
          cr += blue * 0.65 + green * 0.22
          cg += blue * 0.05 - green * 0.12
          cb -= blue * 0.25
          // Milky tone: blacks lifted (the glow lifts them further), whites held down, brighter mids.
          let t = 0.06 + 0.82 * (1 - pow(1 - y, 1.45))
          // Peach-pink in the light, lavender in the shadows.
          cr += 0.10 * t + 0.02 * (1 - t)
          cg += -0.05 * t
          cb += -0.13 * t + 0.02 * (1 - t)
          // Highlights stay pastel and drift to a pink-white haze.
          let h = smooth(0.62, 1.0, t)
          let fade = 1 - 0.35 * h
          var o = (t + cr * fade, t + cg * fade, t + cb * fade)
          let haze = 0.18 * h
          o = (o.0 + (0.975 - o.0) * haze, o.1 + (0.885 - o.1) * haze, o.2 + (0.895 - o.2) * haze)
          let i = ((bi * n + gi) * n + ri) * 4
          cube[i] = Float(max(0, min(1, o.0)))
          cube[i + 1] = Float(max(0, min(1, o.1)))
          cube[i + 2] = Float(max(0, min(1, o.2)))
        }
      }
    }
    return cube.withUnsafeBufferPointer { Data(buffer: $0) }
  }()

  static func addBloom(_ img: CIImage, radius: Double, intensity: Double) -> CIImage {
    guard intensity > 0.001, let f = CIFilter(name: "CIBloom") else { return img }
    f.setValue(img, forKey: kCIInputImageKey)
    f.setValue(radius, forKey: kCIInputRadiusKey)
    f.setValue(intensity, forKey: kCIInputIntensityKey)
    return (f.outputImage ?? img).cropped(to: img.extent)
  }

  static func addFilmGrain(_ img: CIImage, amount: Double) -> CIImage {
    guard amount > 0.001, let noise = CIFilter(name: "CIRandomGenerator")?.outputImage else { return img }
    let e = img.extent
    let mono = noise.cropped(to: e).applyingFilter("CIColorMatrix", parameters: [
      "inputRVector": CIVector(x: 0.33, y: 0.33, z: 0.33, w: 0),
      "inputGVector": CIVector(x: 0.33, y: 0.33, z: 0.33, w: 0),
      "inputBVector": CIVector(x: 0.33, y: 0.33, z: 0.33, w: 0),
      "inputAVector": CIVector(x: 0, y: 0, z: 0, w: amount),
      "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 0),
    ])
    return mono.applyingFilter("CIOverlayBlendMode", parameters: [kCIInputBackgroundImageKey: img]).cropped(to: e)
  }

  static func blend(_ top: CIImage, over bottom: CIImage, mask: CIImage) -> CIImage {
    top.applyingFilter(
      "CIBlendWithRedMask",
      parameters: [kCIInputBackgroundImageKey: bottom, kCIInputMaskImageKey: mask])
  }

  /// Edge-preserving texture smooth inside `mask` only: normalized blur (`blur(img·m) / blur(m)`)
  /// weighted against local luminance edges so skin & shadowed chin texture smooth cleanly while eyes,
  /// lashes, brows, glasses, and lip lines remain sharp.
  static func smoothed(_ img: CIImage, mask: CIImage, amount: Double) -> CIImage {
    guard amount > 0.001 else { return img }
    let e = img.extent
    let sigma = Double(max(e.width, e.height)) * 0.0030
    let black = CIImage(color: CIColor(red: 0, green: 0, blue: 0)).cropped(to: e)
    let inside = blend(img, over: black, mask: mask)
    let num = inside.clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: e)
    let den = mask.clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: e)
    let blurred = divide(num, by: den)
    // Preserve crisp high-contrast features (eyes, lashes, brows, glasses, lip outline) while
    // smoothly evening out uneven skin/chin texture and blemishes inside `mask`.
    let diff = img.applyingFilter("CIDifferenceBlendMode", parameters: [kCIInputBackgroundImageKey: blurred])
    var flatWeight = diff.applyingFilter("CIColorMatrix", parameters: [
      "inputRVector": CIVector(x: -3.59, y: -7.04, z: -1.37, w: 0),
      "inputGVector": CIVector(x: -3.59, y: -7.04, z: -1.37, w: 0),
      "inputBVector": CIVector(x: -3.59, y: -7.04, z: -1.37, w: 0),
      "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
      "inputBiasVector": CIVector(x: 1.25, y: 1.25, z: 1.25, w: 0),
    ]).applyingFilter("CIColorClamp")
    let strength = min(0.76, amount * 0.65)
    flatWeight = flatWeight
      .applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: mask])
      .applyingFilter("CIColorMatrix", parameters: [
        "inputRVector": CIVector(x: strength, y: 0, z: 0, w: 0),
        "inputGVector": CIVector(x: 0, y: strength, z: 0, w: 0),
        "inputBVector": CIVector(x: 0, y: 0, z: strength, w: 0),
        "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
      ])
    return blend(blurred, over: img, mask: flatWeight)
  }

  /// `a / b` per channel (b a grey weight image), clamped to 0...1. CIDivideBlendMode divides the
  /// background by the input, so `b` is the input (checked by tool/ricoh_check.sh).
  static func divide(_ a: CIImage, by b: CIImage) -> CIImage {
    b.applyingFilter("CIDivideBlendMode", parameters: [kCIInputBackgroundImageKey: a])
      .applyingFilter("CIColorClamp")
  }

  /// The CoreImage look for one set of adjustments (keys as `PhotoAdjustments.toNative`).
  static func grade(_ input: CIImage, _ p: [String: Any]) -> CIImage {
    let brightness = number(p["brightness"]), contrast = number(p["contrast"])
    let saturation = number(p["saturation"]), temperature = number(p["temperature"])
    let tint = number(p["tint"]), highlights = number(p["highlights"]), shadows = number(p["shadows"])
    let fade = number(p["fade"]), vignette = number(p["vignette"]), clarity = number(p["clarity"])
    var ci = input
    // Tone curve: the exact 256-entry table the editor shows, as a per-channel colour cube in sRGB.
    if let lutData = p["curveLut"] as? Data, lutData.count == 256,
      let f = CIFilter(name: "CIColorCubeWithColorSpace")
    {
      let lut = [UInt8](lutData)
      let n = 64
      let level = (0..<n).map { Float(lut[Int((Float($0) / Float(n - 1) * 255).rounded())]) / 255 }
      var cube = [Float](repeating: 1, count: n * n * n * 4)
      for b in 0..<n {
        for g in 0..<n {
          for r in 0..<n {
            let i = ((b * n + g) * n + r) * 4
            cube[i] = level[r]
            cube[i + 1] = level[g]
            cube[i + 2] = level[b]
          }
        }
      }
      f.setValue(ci, forKey: kCIInputImageKey)
      f.setValue(n, forKey: "inputCubeDimension")
      f.setValue(cube.withUnsafeBufferPointer { Data(buffer: $0) }, forKey: "inputCubeData")
      f.setValue(sRGB, forKey: "inputColorSpace")
      if let out = f.outputImage { ci = out }
    }
    // Local object micro-contrast / texture pop after tone-mapping highlights with tight radius to avoid halos.
    if clarity > 0.001, let f = CIFilter(name: "CIUnsharpMask") {
      let side = Double(max(input.extent.width, input.extent.height))
      f.setValue(ci, forKey: kCIInputImageKey)
      f.setValue(max(1.0, min(3.2, side * 0.0016)), forKey: kCIInputRadiusKey)
      f.setValue(clarity * 0.38, forKey: kCIInputIntensityKey)
      if let out = f.outputImage { ci = out }
    }
    if abs(brightness) > 0.001 || abs(contrast) > 0.001 || abs(saturation) > 0.001,
      let f = CIFilter(name: "CIColorControls")
    {
      f.setValue(ci, forKey: kCIInputImageKey)
      f.setValue(brightness * 0.35, forKey: kCIInputBrightnessKey)
      f.setValue(1.0 + contrast * 0.6, forKey: kCIInputContrastKey)
      f.setValue(max(0.0, 1.0 + saturation), forKey: kCIInputSaturationKey)
      if let out = f.outputImage { ci = out }
    }
    if abs(temperature) > 0.001 || abs(tint) > 0.001, let f = CIFilter(name: "CITemperatureAndTint") {
      f.setValue(ci, forKey: kCIInputImageKey)
      f.setValue(CIVector(x: 6500, y: 0), forKey: "inputNeutral")
      f.setValue(CIVector(x: 6500 - temperature * 2200, y: -tint * 60), forKey: "inputTargetNeutral")
      if let out = f.outputImage { ci = out }
    }
    if abs(highlights) > 0.001 || abs(shadows) > 0.001, let f = CIFilter(name: "CIHighlightShadowAdjust") {
      f.setValue(ci, forKey: kCIInputImageKey)
      f.setValue(max(0.0, min(1.0, 1.0 + highlights * 0.6)), forKey: "inputHighlightAmount")
      f.setValue(max(-1.0, min(1.0, shadows * 0.8)), forKey: "inputShadowAmount")
      if let out = f.outputImage { ci = out }
    }
    if fade > 0.001, let f = CIFilter(name: "CIToneCurve") {
      f.setValue(ci, forKey: kCIInputImageKey)
      let lift = fade * 0.14
      f.setValue(CIVector(x: 0.0, y: lift), forKey: "inputPoint0")
      f.setValue(CIVector(x: 0.25, y: 0.25 + lift * 0.5), forKey: "inputPoint1")
      f.setValue(CIVector(x: 0.5, y: 0.5), forKey: "inputPoint2")
      f.setValue(CIVector(x: 0.75, y: 0.75), forKey: "inputPoint3")
      f.setValue(CIVector(x: 1.0, y: 1.0 - fade * 0.05), forKey: "inputPoint4")
      if let out = f.outputImage { ci = out }
    }
    if vignette > 0.001, let f = CIFilter(name: "CIVignette") {
      f.setValue(ci, forKey: kCIInputImageKey)
      f.setValue(vignette * 1.8, forKey: kCIInputIntensityKey)
      f.setValue(1.4, forKey: kCIInputRadiusKey)
      if let out = f.outputImage { ci = out }
    }
    return ci
  }

  /// Crops to [left, top, width, height], normalized in the upright photo (top-left origin).
  static func crop(_ ci: CIImage, _ c: [CGFloat]) -> CIImage {
    let e = ci.extent
    // CoreImage's origin is bottom-left, so the top edge flips.
    let rect = CGRect(
      x: e.minX + c[0] * e.width, y: e.minY + (1 - c[1] - c[3]) * e.height,
      width: c[2] * e.width, height: c[3] * e.height
    ).integral.intersection(e)
    return ci.cropped(to: rect).transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
  }

  /// Scales down so the longest side is at most `maxSide`.
  static func fit(_ ci: CIImage, maxSide: CGFloat) -> CIImage {
    let e = ci.extent
    let s = min(1, maxSide / max(e.width, e.height))
    guard s < 1 else { return ci }
    return ci.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: s, kCIInputAspectRatioKey: 1])
  }

  /// JPEG of an upright image (no orientation tag needed).
  static func jpeg(_ ci: CIImage, context: CIContext, quality: CGFloat) -> Data? {
    let e = ci.extent.integral
    let img = ci.cropped(to: e).transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
    return context.jpegRepresentation(
      of: img, colorSpace: sRGB,
      options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): quality])
  }

  // MARK: Object eraser (MI-GAN 512 Places2, MIT, Picsart AI Research; see tool/migan_convert.py)

  /// One brush stroke: points normalized to the upright photo (0..1, top-left origin) and the brush
  /// radius as a fraction of the photo's longest side.
  struct EraseStroke {
    let points: [CGPoint]
    let radius: CGFloat

    static func list(_ v: Any?) -> [EraseStroke] {
      (v as? [Any] ?? []).compactMap { item in
        guard let d = item as? [String: Any], let flat = d["points"] as? [NSNumber], flat.count >= 2 else { return nil }
        let pts = stride(from: 0, to: flat.count - 1, by: 2).map {
          CGPoint(x: flat[$0].doubleValue, y: flat[$0 + 1].doubleValue)
        }
        return EraseStroke(points: pts, radius: CGFloat((d["r"] as? NSNumber)?.doubleValue ?? 0.02))
      }
    }
  }

  /// Fills each stroke in turn with what MI-GAN paints there: a square around the stroke (with
  /// context margin) goes through the model at 512 px, then is blended back through a dilated,
  /// feathered copy of the stroke so no seam shows. Works at any resolution: preview and full-size
  /// save give the same picture because every size is relative to the photo.
  static func erase(_ up: CIImage, strokes: [EraseStroke], model: MLModel, context: CIContext) -> CIImage {
    let e = up.extent.integral
    let W = Int(e.width), H = Int(e.height)
    guard !strokes.isEmpty, W > 16, H > 16,
      let cg = context.createCGImage(up, from: e, format: .RGBA8, colorSpace: sRGB),
      let canvas = CGContext(
        data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: sRGB,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return up }
    canvas.draw(cg, in: CGRect(x: 0, y: 0, width: W, height: H))
    let longSide = CGFloat(max(W, H))
    let n = 512

    for stroke in strokes {
      // Stroke in pixels (top-left origin), widened a little: brushes tend to hug the object.
      let pts = stroke.points.map { CGPoint(x: $0.x * CGFloat(W), y: $0.y * CGFloat(H)) }
      let r = max(2, stroke.radius * longSide) + max(4, longSide * 0.008)
      let minX = pts.map(\.x).min()! - r, maxX = pts.map(\.x).max()! + r
      let minY = pts.map(\.y).min()! - r, maxY = pts.map(\.y).max()! + r
      let span = max(maxX - minX, maxY - minY)
      let side = min(CGFloat(min(W, H)), max(span * 1.6 + longSide * 0.06, min(CGFloat(min(W, H)), 512)))
      let cx = (minX + maxX) / 2, cy = (minY + maxY) / 2
      let x0 = max(0, min(CGFloat(W) - side, cx - side / 2)).rounded(.down)
      let y0 = max(0, min(CGFloat(H) - side, cy - side / 2)).rounded(.down)
      let region = CGRect(x: x0, y: y0, width: side.rounded(.down), height: side.rounded(.down))

      /// The stroke drawn into a `size` gray bitmap covering `region` (white = erase).
      func strokeMask(_ size: Int, extra: CGFloat) -> [UInt8] {
        var buf = [UInt8](repeating: 0, count: size * size)
        buf.withUnsafeMutableBytes { b in
          guard let c = CGContext(
            data: b.baseAddress, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
          else { return }
          let k = CGFloat(size) / region.width
          // Memory row 0 is the top; CG's y axis points up.
          c.translateBy(x: 0, y: CGFloat(size))
          c.scaleBy(x: k, y: -k)
          c.translateBy(x: -region.minX, y: -region.minY)
          c.setStrokeColor(gray: 1, alpha: 1)
          c.setFillColor(gray: 1, alpha: 1)
          c.setLineCap(.round)
          c.setLineJoin(.round)
          c.setLineWidth(2 * (r + extra))
          if pts.count == 1 {
            c.fillEllipse(in: CGRect(x: pts[0].x - r - extra, y: pts[0].y - r - extra, width: 2 * (r + extra), height: 2 * (r + extra)))
          } else {
            c.addLines(between: pts)
            c.strokePath()
          }
        }
        return buf
      }

      // The region at 512 px, as the model sees it.
      guard let full = canvas.makeImage(),
        let crop = full.cropping(to: region),
        let small = CGContext(
          data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: sRGB,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { continue }
      small.interpolationQuality = .high
      small.draw(crop, in: CGRect(x: 0, y: 0, width: n, height: n))
      guard let px = small.data?.assumingMemoryBound(to: UInt8.self),
        let input = try? MLMultiArray(shape: [1, 4, NSNumber(value: n), NSNumber(value: n)], dataType: .float32)
      else { continue }
      let hole = strokeMask(n, extra: 0)
      let inp = input.dataPointer.assumingMemoryBound(to: Float.self)
      let plane = n * n
      for i in 0..<plane {
        let keep: Float = hole[i] > 127 ? 0 : 1 // the model wants 1 = known, 0 = fill
        inp[i] = keep - 0.5
        for ch in 0..<3 {
          inp[(ch + 1) * plane + i] = (Float(px[i * 4 + ch]) / 127.5 - 1) * keep
        }
      }
      guard let out = try? model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["input": input])),
        let pred = out.featureValue(for: "output")?.multiArrayValue
      else { continue }
      let st = pred.strides.map(\.intValue)
      var outF = [Float](repeating: 0, count: plane * 3) // 0..255, channel-interleaved
      let o32 = pred.dataType == .float32 ? pred.dataPointer.assumingMemoryBound(to: Float.self) : nil
      for y in 0..<n {
        for x in 0..<n {
          for ch in 0..<3 {
            let k = ch * st[1] + y * st[2] + x * st[3]
            let v = o32?[k] ?? pred[k].floatValue
            outF[(y * n + x) * 3 + ch] = (v * 0.5 + 0.5) * 255
          }
        }
      }
      // The model's fill tone drifts from the photo (a flat average, often a little off), and its
      // copy of the known area doesn't match the photo either, so its raw output breaks at the hole
      // edge. Poisson-style fix on a coarse grid: on the cells just outside the hole, take
      // photo - (model's fill just inside), then stretch that difference across the hole as a
      // smooth membrane. The fill then meets every neighbour exactly and keeps its own texture.
      let g = 128, cell = n / g
      var holeCell = [Bool](repeating: false, count: g * g)
      var fillMean = [[Double]](repeating: [Double](repeating: 0, count: g * g), count: 3)
      var photoMean = [[Double]](repeating: [Double](repeating: 0, count: g * g), count: 3)
      var photoCnt = [Double](repeating: 0, count: g * g)
      for gy in 0..<g {
        for gx in 0..<g {
          var hc = 0.0, kc = 0.0, hs = [0.0, 0.0, 0.0], ks = [0.0, 0.0, 0.0]
          for y in (gy * cell)..<((gy + 1) * cell) {
            for x in (gx * cell)..<((gx + 1) * cell) {
              let i = y * n + x
              if hole[i] > 127 {
                hc += 1
                for ch in 0..<3 { hs[ch] += Double(outF[i * 3 + ch]) }
              } else {
                kc += 1
                for ch in 0..<3 { ks[ch] += Double(px[i * 4 + ch]) }
              }
            }
          }
          let c = gy * g + gx
          holeCell[c] = hc > 0
          photoCnt[c] = kc
          for ch in 0..<3 {
            if hc > 0 { fillMean[ch][c] = hs[ch] / hc }
            if kc > 0 { photoMean[ch][c] = ks[ch] / kc }
          }
        }
      }
      // Boundary values: real-photo cells next to the hole.
      var fixed = [Bool](repeating: false, count: g * g)
      var fixedD = [[Double]](repeating: [Double](repeating: 0, count: g * g), count: 3)
      for gy in 0..<g {
        for gx in 0..<g where photoCnt[gy * g + gx] >= Double(cell * cell) * 0.5 {
          var nb = [Int]()
          for (dx, dy) in [(-1, 0), (1, 0), (0, -1), (0, 1), (-1, -1), (1, 1), (-1, 1), (1, -1)] {
            let x = gx + dx, y = gy + dy
            if x >= 0, y >= 0, x < g, y < g, holeCell[y * g + x] { nb.append(y * g + x) }
          }
          guard !nb.isEmpty else { continue }
          let c = gy * g + gx
          fixed[c] = true
          for ch in 0..<3 {
            let inside = nb.map { fillMean[ch][$0] }.reduce(0, +) / Double(nb.count)
            fixedD[ch][c] = photoMean[ch][c] - inside
          }
        }
      }
      var field = fixedD
      for ch in 0..<3 {
        let known = (0..<(g * g)).filter { fixed[$0] }
        let mean = known.isEmpty ? 0 : known.map { fixedD[ch][$0] }.reduce(0, +) / Double(known.count)
        var v = fixedD[ch].enumerated().map { fixed[$0.offset] ? $0.element : mean }
        // ponytail: plain Jacobi, 400 sweeps at 128²; multigrid if huge strokes ever look flat.
        for _ in 0..<400 {
          var nv = v
          for y in 0..<g {
            for x in 0..<g where !fixed[y * g + x] {
              let l = v[y * g + max(0, x - 1)], r = v[y * g + min(g - 1, x + 1)]
              let u = v[max(0, y - 1) * g + x], d = v[min(g - 1, y + 1) * g + x]
              nv[y * g + x] = (l + r + u + d) / 4
            }
          }
          v = nv
        }
        field[ch] = v
      }
      var rgba = [UInt8](repeating: 255, count: plane * 4)
      for y in 0..<n {
        for x in 0..<n {
          let i = y * n + x
          // Bilinear sample of the membrane at this pixel (cell centres).
          let fx = max(0, min(Double(g - 1), (Double(x) + 0.5) / Double(cell) - 0.5))
          let fy = max(0, min(Double(g - 1), (Double(y) + 0.5) / Double(cell) - 0.5))
          let x0 = Int(fx), y0 = Int(fy), x1 = min(g - 1, x0 + 1), y1 = min(g - 1, y0 + 1)
          let tx = fx - Double(x0), ty = fy - Double(y0)
          for ch in 0..<3 {
            let f = field[ch]
            let c = (f[y0 * g + x0] * (1 - tx) + f[y0 * g + x1] * tx) * (1 - ty)
              + (f[y1 * g + x0] * (1 - tx) + f[y1 * g + x1] * tx) * ty
            // Real pixels keep the photo exactly; the hole gets the model plus the membrane.
            let v = hole[i] <= 127 ? Double(px[i * 4 + ch]) : Double(outF[i * 3 + ch]) + c
            rgba[i * 4 + ch] = UInt8(max(0, min(255, v)))
          }
        }
      }
      guard let provider = CGDataProvider(data: Data(rgba) as CFData),
        let painted = CGImage(
          width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: n * 4, space: sRGB,
          bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider,
          decode: nil, shouldInterpolate: true, intent: .defaultIntent)
      else { continue }

      // Blend mask: the stroke, a bit wider, feathered (white = take the painted pixels).
      let mSize = min(Int(region.width), 1024)
      let feather = Double(mSize) * 0.008 + 1.5
      var hard = strokeMask(mSize, extra: CGFloat(feather * 1.5) * region.width / CGFloat(mSize))
      let soft = hard.withUnsafeMutableBytes { b -> CGImage? in
        guard let c = CGContext(
          data: b.baseAddress, width: mSize, height: mSize, bitsPerComponent: 8, bytesPerRow: mSize,
          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
          let img = c.makeImage()
        else { return nil }
        let blurred = CIImage(cgImage: img).clampedToExtent().applyingGaussianBlur(sigma: feather)
          .cropped(to: CGRect(x: 0, y: 0, width: mSize, height: mSize))
        return context.createCGImage(blurred, from: blurred.extent, format: .L8, colorSpace: CGColorSpaceCreateDeviceGray())
      }
      guard let softMask = soft else { continue }
      // The painted region back over the photo, through the soft mask (CG coordinates: y up).
      let dst = CGRect(x: region.minX, y: CGFloat(H) - region.maxY, width: region.width, height: region.height)
      canvas.saveGState()
      canvas.clip(to: dst, mask: softMask)
      canvas.interpolationQuality = .high
      canvas.draw(painted, in: dst)
      canvas.restoreGState()
    }
    guard let result = canvas.makeImage() else { return up }
    return CIImage(cgImage: result).transformed(by: CGAffineTransform(translationX: e.minX, y: e.minY))
  }
}
// MARK: - END PIPELINE

// MARK: - BEGIN FACES (also compiled by tool/faces_check.sh)

/// On-device "People": finds faces (Vision), aligns each to the ArcFace 5-point template, embeds it
/// with SFace (Apache-2.0, OpenCV Zoo; tool/sface_convert.py) and groups embeddings by cosine
/// similarity. ponytail: greedy centroid grouping, so twins/look-alikes can merge and one person can
/// split across very different looks; a "merge people" action if that matters.
enum FaceIndex {
  /// Min average face-to-face similarity between two clusters to call them one person. Tuned with
  /// tool/faces_check.sh on three Drive sets (2, 6 and ~13 people): 0.35 merged look-alikes in the
  /// big set, 0.45 split people more; 0.4 kept each group one person.
  static var minSimilarity: Float = 0.4
  /// Faces turned further than this (|yaw|, radians; Vision reports 45° steps) aren't grouped.
  static let maxYaw: Float = 1.0
  /// Groups smaller than this are left out of the person list (their photos stay under All). A face
  /// seen once was nearly always a blurred, cut-off or turned shot of someone already listed (8 of 8
  /// in a 6-person Drive set); neither similarity nor sharpness told them apart.
  static let minGroup = 2
  /// Groups this small are usually blurred, turned or odd-expression shots of someone already found.
  /// They join the bigger group they're most like when the match is at least [absorbSimilarity].
  /// Measured with tool/faces_check.sh: such leftovers matched their own person at 0.35–0.39, but
  /// different people also reach 0.32–0.36, so lower values merge strangers. The rest is left to the
  /// user's "Merge with…" (FaceStore.merge).
  static let smallGroup = 5
  static var absorbSimilarity: Float = 0.34
  /// Scan size: 1024 px keeps faces in group shots big enough to recognise.
  static let scanSide: CGFloat = 1024

  static var model: MLModel?  // set by the app (and the Mac harness)

  struct Face {
    var print: [Float]  // L2-normalised SFace embedding; empty when the face can't be grouped
    var crop: Data  // small JPEG for the avatar
  }

  /// ArcFace template for a 112 px face: eyes, nose tip, mouth corners (y down).
  private static let template: [CGPoint] = [
    CGPoint(x: 38.2946, y: 51.6963), CGPoint(x: 73.5318, y: 51.5014), CGPoint(x: 56.0252, y: 71.7366),
    CGPoint(x: 41.5493, y: 92.3655), CGPoint(x: 70.7299, y: 92.2041),
  ]

  /// Faces in an upright image, ignoring tiny background ones (under 4% of the image).
  static func faces(in cg: CGImage) -> [Face] {
    let req = VNDetectFaceLandmarksRequest()
    try? VNImageRequestHandler(cgImage: cg, orientation: .up).perform([req])
    let W = CGFloat(cg.width), H = CGFloat(cg.height)
    return (req.results ?? []).compactMap { o in
      let b = o.boundingBox
      guard b.width >= 0.04 || b.height >= 0.04 else { return nil }
      let side = max(b.width * W, b.height * H) * 1.2
      let r = CGRect(x: b.midX * W - side / 2, y: (1 - b.midY) * H - side / 2, width: side, height: side)
        .intersection(CGRect(x: 0, y: 0, width: W, height: H)).integral
      let jpeg = cg.cropping(to: r).flatMap { jpegData($0, maxSide: 120) } ?? Data()
      guard abs(o.yaw?.floatValue ?? 0) <= maxYaw, let print = embed(cg, o) else { return Face(print: [], crop: jpeg) }
      return Face(print: print, crop: jpeg)
    }
  }

  /// SFace embedding of one detected face, or nil without landmarks/model or for an upside-down fit.
  static func embed(_ cg: CGImage, _ o: VNFaceObservation) -> [Float]? {
    guard let model, let lm = o.landmarks, let le = lm.leftPupil, let re = lm.rightPupil,
      let nose = lm.noseCrest ?? lm.nose, let lips = lm.outerLips
    else { return nil }
    let W = CGFloat(cg.width), H = CGFloat(cg.height)
    func pts(_ r: VNFaceLandmarkRegion2D) -> [CGPoint] {
      r.pointsInImage(imageSize: CGSize(width: W, height: H)).map { CGPoint(x: $0.x, y: H - $0.y) }
    }
    let eyes = (pts(le) + pts(re)).sorted { $0.x < $1.x }
    let mouth = pts(lips).sorted { $0.x < $1.x }
    guard let l = eyes.first, let r = eyes.last, let tip = pts(nose).max(by: { $0.y < $1.y }),
      let ml = mouth.first, let mr = mouth.last, (ml.y + mr.y) / 2 > (l.y + r.y) / 2  // eyes above mouth
    else { return nil }
    // Least-squares similarity transform (rotation, scale, shift) from the 5 points to the template.
    let src = [l, r, tip, ml, mr]
    let n = CGFloat(src.count)
    let pc = CGPoint(x: src.map(\.x).reduce(0, +) / n, y: src.map(\.y).reduce(0, +) / n)
    let qc = CGPoint(x: template.map(\.x).reduce(0, +) / n, y: template.map(\.y).reduce(0, +) / n)
    var a: CGFloat = 0, bb: CGFloat = 0, d: CGFloat = 0
    for (p, q) in zip(src, template) {
      let px = p.x - pc.x, py = p.y - pc.y, qx = q.x - qc.x, qy = q.y - qc.y
      a += px * qx + py * qy
      bb += px * qy - py * qx
      d += px * px + py * py
    }
    guard d > 0 else { return nil }
    a /= d
    bb /= d
    let t = CGAffineTransform(a: a, b: bb, c: -bb, d: a, tx: qc.x - (a * pc.x - bb * pc.y), ty: qc.y - (bb * pc.x + a * pc.y))
    var px = [UInt8](repeating: 0, count: 112 * 112 * 4)
    guard let ctx = CGContext(data: &px, width: 112, height: 112, bitsPerComponent: 8, bytesPerRow: 112 * 4,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { return nil }
    // CG is y-up: flip to image space, map with the transform, then draw the (y-up) source.
    ctx.translateBy(x: 0, y: 112)
    ctx.scaleBy(x: 1, y: -1)
    ctx.concatenate(t)
    ctx.translateBy(x: 0, y: H)
    ctx.scaleBy(x: 1, y: -1)
    ctx.interpolationQuality = .high
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: W, height: H))
    guard let input = try? MLMultiArray(shape: [1, 3, 112, 112], dataType: .float32) else { return nil }
    let ptr = input.dataPointer.bindMemory(to: Float32.self, capacity: 3 * 112 * 112)
    let plane = 112 * 112
    for i in 0..<plane {  // BGR, 0..255, as SFace was trained (OpenCV)
      ptr[i] = Float32(px[i * 4 + 2])
      ptr[plane + i] = Float32(px[i * 4 + 1])
      ptr[2 * plane + i] = Float32(px[i * 4])
    }
    guard let feats = try? MLDictionaryFeatureProvider(dictionary: ["data": input]),
      let out = try? model.prediction(from: feats).featureValue(for: "embedding")?.multiArrayValue
    else { return nil }
    var v = (0..<out.count).map { out[$0].floatValue }
    let norm = v.reduce(0) { $0 + $1 * $1 }.squareRoot()
    guard norm > 0 else { return nil }
    for i in v.indices { v[i] /= norm }
    return v
  }

  static func similarity(_ a: [Float], _ b: [Float]) -> Float {
    var s: Float = 0
    for i in 0..<min(a.count, b.count) { s += a[i] * b[i] }
    return s
  }

  /// Similarity for the first, tight pass (near-duplicate shots of one face).
  static var tightSimilarity: Float = 0.6

  /// Groups embeddings into people, largest first (indices into [prints]). Two passes so the result
  /// doesn't depend on photo order: tight clusters first (a face joins one only above
  /// [tightSimilarity]), then the two most similar clusters merge, again
  /// and again, while their average face-to-face similarity stays above [minSimilarity].
  static func group(_ prints: [[Float]]) -> [[Int]] {
    // 1. Tight clusters.
    var members: [[Int]] = []
    var sums: [[Float]] = []
    var means: [[Float]] = []
    func unit(_ v: [Float]) -> [Float] {
      let n = v.reduce(0) { $0 + $1 * $1 }.squareRoot()
      return n > 0 ? v.map { $0 / n } : v
    }
    for (i, p) in prints.enumerated() {
      var best = (-1, -Float.infinity)
      for (k, m) in means.enumerated() {
        let s = similarity(p, m)
        if s > best.1 { best = (k, s) }
      }
      if best.0 >= 0 && best.1 >= tightSimilarity {
        members[best.0].append(i)
        sums[best.0] = zip(sums[best.0], p).map(+)
        means[best.0] = unit(sums[best.0])
      } else {
        members.append([i])
        sums.append(p)
        means.append(p)
      }
    }
    // 2. Merge the most similar pair while it's similar enough. Each cluster remembers its most
    // similar partner, so a merge only rescans the rows that pointed at the merged pair.
    let k = means.count
    var alive = [Bool](repeating: true, count: k)
    var partner = [Int](repeating: -1, count: k)
    var partnerSim = [Float](repeating: -.infinity, count: k)
    // Average linkage: the mean similarity over every pair of faces across two clusters, which is
    // sum(A)·sum(B) / (|A|·|B|). Unlike comparing mean faces, it doesn't drift as clusters grow (big
    // clusters' mean faces look generic and snowballed different people together).
    func link(_ a: Int, _ c: Int) -> Float {
      similarity(sums[a], sums[c]) / Float(members[a].count * members[c].count)
    }
    func rescan(_ a: Int) {
      partner[a] = -1
      partnerSim[a] = -.infinity
      for c in 0..<k where alive[c] && c != a {
        let s = link(a, c)
        if s > partnerSim[a] { (partner[a], partnerSim[a]) = (c, s) }
      }
    }
    for a in 0..<k { rescan(a) }
    while true {
      var a = -1
      for i in 0..<k where alive[i] && partner[i] >= 0 && (a < 0 || partnerSim[i] > partnerSim[a]) { a = i }
      guard a >= 0, partnerSim[a] >= minSimilarity else { break }
      let b = partner[a]
      members[a] += members[b]
      sums[a] = zip(sums[a], sums[b]).map(+)
      alive[b] = false
      rescan(a)
      for c in 0..<k where alive[c] && c != a {
        if partner[c] == a || partner[c] == b {
          rescan(c)
        } else {
          let s = link(c, a)
          if s > partnerSim[c] { (partner[c], partnerSim[c]) = (a, s) }
        }
      }
    }
    // 3. Small leftovers join their closest big group, judged against the big groups as they stood
    // (so the order of joins doesn't matter).
    let big = (0..<k).filter { alive[$0] && members[$0].count > smallGroup }
    var joined: [Int: [Int]] = [:]
    for c in 0..<k where alive[c] && members[c].count <= smallGroup {
      guard let b = big.max(by: { link(c, $0) < link(c, $1) }), link(c, b) >= absorbSimilarity else { continue }
      joined[b, default: []] += members[c]
      alive[c] = false
    }
    for (b, extra) in joined { members[b] += extra }
    return (0..<k).filter { alive[$0] }.map { members[$0].sorted() }
      .sorted { $0.count != $1.count ? $0.count > $1.count : $0[0] < $1[0] }
  }

  static func jpegData(_ cg: CGImage, maxSide: CGFloat) -> Data? {
    let s = min(1, maxSide / CGFloat(max(cg.width, cg.height)))
    let w = max(1, Int(CGFloat(cg.width) * s)), h = max(1, Int(CGFloat(cg.height) * s))
    guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { return nil }
    ctx.interpolationQuality = .high
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
    guard let out = ctx.makeImage() else { return nil }
    let data = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(dest, out, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
    return CGImageDestinationFinalize(dest) ? data as Data : nil
  }
}

// MARK: - END FACES

extension AppDelegate {
  /// The photo's on-device scan-size thumbnail, drawn upright (face boxes and crops need upright pixels).
  func uprightThumb(_ id: String) -> CGImage? {
    guard let asset = asset(id) else { return nil }
    let opts = PHImageRequestOptions()
    opts.isSynchronous = true
    opts.isNetworkAccessAllowed = false
    opts.deliveryMode = .highQualityFormat
    opts.resizeMode = .fast
    var image: UIImage?
    imageManager.requestImage(
      for: asset, targetSize: CGSize(width: FaceIndex.scanSide, height: FaceIndex.scanSide), contentMode: .aspectFit,
      options: opts
    ) { img, _ in image = img }
    guard let image else { return nil }
    if image.imageOrientation == .up, let cg = image.cgImage { return cg }
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    return UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
      image.draw(in: CGRect(origin: .zero, size: image.size))
    }.cgImage
  }
}

/// Faces found per photo (local asset id or Drive file id), kept in Application Support so each
/// photo is scanned once. Face prints never leave the phone and are never logged. Use on [queue].
enum FaceStore {
  static let queue = DispatchQueue(label: "dev.fujiconnect.faces", qos: .utility)
  private static let url: URL = {
    let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try? FileManager.default.removeItem(at: dir.appendingPathComponent("faces.plist"))  // v1: Vision prints
    return dir.appendingPathComponent("faces-sface.plist")
  }()
  private struct Stored: Codable { var print: Data; var crop: Data }  // print: raw Float32s
  private static var dirty = false

  static var byPhoto: [String: [FaceIndex.Face]] = {
    guard let data = try? Data(contentsOf: url),
      let raw = try? PropertyListDecoder().decode([String: [Stored]].self, from: data)
    else { return [:] }
    return raw.mapValues {
      $0.map { FaceIndex.Face(print: $0.print.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }, crop: $0.crop) }
    }
  }()

  /// "These faces are one person", from the user's Merge: face key ("photoId#index") → person label.
  private static let labelsURL = url.deletingLastPathComponent().appendingPathComponent("face-people.plist")
  static var labels: [String: String] = {
    guard let data = try? Data(contentsOf: labelsURL) else { return [:] }
    return (try? PropertyListDecoder().decode([String: String].self, from: data)) ?? [:]
  }()

  private static func write(_ data: Data?, to url: URL) {
    guard let data, (try? data.write(to: url, options: .atomic)) != nil else { return }
    var u = url
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try? u.setResourceValues(values)
  }

  static func record(_ id: String, _ faces: [FaceIndex.Face]) {
    byPhoto[id] = faces
    dirty = true
  }

  /// Writes the cache if anything changed (called with each group refresh, not every batch). Kept
  /// out of iCloud/iTunes backups: face data stays on this phone.
  static func saveIfNeeded() {
    guard dirty else { return }
    dirty = false
    let raw = byPhoto.mapValues { $0.map { Stored(print: $0.print.withUnsafeBufferPointer { Data(buffer: $0) }, crop: $0.crop) } }
    let enc = PropertyListEncoder()
    enc.outputFormat = .binary
    write(try? enc.encode(raw), to: url)
  }

  /// The faces of these photos grouped into people (indices into keys), the user's merges applied.
  private static func cluster(_ ids: [String]) -> (withFaces: [String], prints: [[Float]],
    keys: [String], crops: [Data], groups: [[Int]]) {
    var withFaces: [String] = [], prints: [[Float]] = [], keys: [String] = [], crops: [Data] = []
    for id in ids {
      guard let faces = byPhoto[id], !faces.isEmpty else { continue }
      withFaces.append(id)
      for (i, f) in faces.enumerated() where !f.print.isEmpty {
        prints.append(f.print)
        keys.append("\(id)#\(i)")
        crops.append(f.crop)
      }
    }
    let groups = FaceIndex.group(prints)
    // Groups holding faces with the same label are one person.
    var parent = Array(groups.indices)
    func root(_ x: Int) -> Int { parent[x] == x ? x : root(parent[x]) }
    var first: [String: Int] = [:]
    for (g, members) in groups.enumerated() {
      for i in members {
        guard let l = labels[keys[i]] else { continue }
        if let f = first[l] { parent[root(g)] = root(f) } else { first[l] = g }
      }
    }
    var merged: [Int: [Int]] = [:]
    for g in groups.indices { merged[root(g), default: []] += groups[g] }
    let people = merged.values.map { $0.sorted() }
      .sorted { $0.count != $1.count ? $0.count > $1.count : $0[0] < $1[0] }
    return (withFaces, prints, keys, crops, people)
  }

  /// The user says the people holding faces [a] and [b] are one: label every face of both alike.
  static func merge(_ ids: [String], _ a: String, _ b: String) {
    let c = cluster(ids)
    let faces = c.groups.filter { $0.contains { [a, b].contains(c.keys[$0]) } }.flatMap { $0 }.map { c.keys[$0] }
    let old = Set(faces.compactMap { labels[$0] })
    let label = old.first ?? UUID().uuidString
    for (k, l) in labels where old.contains(l) { labels[k] = label }  // earlier merges stay together
    for k in faces { labels[k] = label }
    saveLabels()
  }

  /// Undoes the user's merges for the person holding face [key].
  static func unmerge(_ ids: [String], _ key: String) {
    let c = cluster(ids)
    guard let g = c.groups.first(where: { $0.contains { c.keys[$0] == key } }) else { return }
    let old = Set(g.compactMap { labels[c.keys[$0]] })
    labels = labels.filter { !old.contains($0.value) }
    saveLabels()
  }

  private static func saveLabels() {
    let enc = PropertyListEncoder()
    enc.outputFormat = .binary
    write(try? enc.encode(labels), to: labelsURL)
  }

  /// For these photos: which show a face, and the people (big enough groups) with a cover face.
  static func groups(_ ids: [String]) -> [String: Any] {
    let (withFaces, prints, keys, crops, groups) = cluster(ids)
    let people: [[String: Any]] = groups.filter { $0.count >= FaceIndex.minGroup }.map { g in
      var seen = Set<String>()
      let photos = g.map { String(keys[$0].prefix { $0 != "#" }) }.filter { seen.insert($0).inserted }
      // Cover: the face nearest the group's average, i.e. the most typical shot of this person.
      let mean = g.reduce(into: [Float](repeating: 0, count: prints[g[0]].count)) { m, i in
        for k in m.indices { m[k] += prints[i][k] / Float(g.count) }
      }
      let cover = g.max { FaceIndex.similarity(prints[$0], mean) < FaceIndex.similarity(prints[$1], mean) }!
      return ["cover": FlutterStandardTypedData(bytes: crops[cover]), "ids": photos, "key": keys[cover],
        "merged": g.contains { labels[keys[$0]] != nil }]
    }
    return ["withFaces": withFaces, "people": people]
  }
}
