# Lasso

An iPhone app that finds photos of one person, tidies your camera roll and files, and keeps the photos you'd rather not see in a private vault.

Written in SwiftUI. Photos are analysed on the phone, and Lasso never uploads them.

<p>
<img src="Screenshots/home.png" width="19%" alt="Home, with free space and what can be cleared">
<img src="Screenshots/find.png" width="19%" alt="Find, with the matches for one person">
<img src="Screenshots/sort.png" width="19%" alt="Sort, with places grouped by country">
<img src="Screenshots/files.png" width="19%" alt="Files, with big, old and duplicate files">
<img src="Screenshots/vault.png" width="19%" alt="Vault, with separate vaults">
</p>

The people in these screenshots are drawings, not real people.

## What it does

- **Find someone:** pick 3 to 5 photos of a person and Lasso looks for the rest, in photos and videos. It asks "Is this them?" about a few faces and learns from your answers.
- **Clean up:** finds copies and lookalikes, screenshots, big videos and blurry shots. Swipe through them or pick from a grid.
- **Sort:** browse places by country or search for one, or pick a date on a calendar. Put photos into albums.
- **Files:** finds big, old and duplicate files in folders you choose. It can sort them into folders, and shows you the plan first.
- **Vault:** hides photos from your camera roll behind Face ID, with separate vaults for different people. Look through them like a normal photo library. If some were hidden by mistake, it helps you find them and asks before unhiding any.
- **Viewing photos:** a full-screen viewer for photos and videos. Swipe down to close, swipe up for details. In the grids, pinch to zoom in or out, slide to select several, and show only photos or only videos.

Lasso only deletes what you choose, and iOS asks you to confirm before any photo goes.

## How it finds someone

1. Apple's Vision framework finds the faces, and a face recognition model (SFace, running in Core ML) compares them with the photos you picked.
2. When a face isn't clear enough, `DayMatcher.swift` looks at the rest of that day: better shots of the same face, the same outfit, and photos taken minutes apart.
3. For photos with no visible face, `Clues.swift` weighs up clothes, hair, time and place.

## Run it

You need a Mac with Xcode and an iPhone on iOS 17 or later. There's no App Store version.

1. Open `OutOfSight.xcodeproj`. The project still has the app's old name.
2. Under **Signing & Capabilities**, choose your own team and change the bundle ID to something unique.
3. Put the same ID, followed by `.scan`, in `Info.plist` and at the top of `BackgroundScan.swift`. Scanning in the background needs it.
4. Plug in your iPhone and press Run.

## Known limits

- This is a prototype. Accuracy has been measured on made-up photo libraries, not yet on a real one.
- Faces that are side-on, blurry or very small are often missed.
- While Apple's Hidden album is locked, no app can unhide or delete the photos in it. The vault shows Lasso's own copies instead.
- Deleting the app deletes those copies. The originals stay in the Hidden album.
- Photos kept in iCloud are downloaded to be checked, unless you turn that off.
- Place names come from Apple Maps, which is sent rough locations and never photos.

## Credits

The face recognition model is SFace from [OpenCV Zoo](https://github.com/opencv/opencv_zoo), converted to Core ML. It's under the Apache 2.0 licence, included in `OutOfSight/SFace-LICENSE.txt`.
