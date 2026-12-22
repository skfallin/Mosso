<a id="readme-top"></a>

<!-- PROJECT SHIELDS -->
[![Contributors][contributors-shield]][contributors-url]
[![Forks][forks-shield]][forks-url]
[![Stargazers][stars-shield]][stars-url]
[![Issues][issues-shield]][issues-url]
[![AGPL-3.0][license-shield]][license-url]



<!-- PROJECT LOGO -->
<br />
<div align="center">
  <a href="https://github.com/skfallin/Mosso">
    <img src="images/logo.png" alt="Mosso icon" width="80" height="80">
  </a>

<h3 align="center">Mosso</h3>

  <p align="center">
    An iPhone app that turns videos, GIFs and photos into WhatsApp stickers, with sound if you want it.
    <br />
    <a href="#how-it-works"><strong>See how it works »</strong></a>
    <br />
    <br />
    <a href="#usage">View Screenshots</a>
    &middot;
    <a href="https://github.com/skfallin/Mosso/issues/new?labels=bug">Report Bug</a>
    &middot;
    <a href="https://github.com/skfallin/Mosso/issues/new?labels=enhancement">Request Feature</a>
  </p>
</div>



<!-- TABLE OF CONTENTS -->
<details>
  <summary>Table of Contents</summary>
  <ol>
    <li>
      <a href="#about-the-project">About The Project</a>
      <ul>
        <li><a href="#how-it-works">How It Works</a></li>
        <li><a href="#built-with">Built With</a></li>
      </ul>
    </li>
    <li>
      <a href="#getting-started">Getting Started</a>
      <ul>
        <li><a href="#prerequisites">Prerequisites</a></li>
        <li><a href="#installation">Installation</a></li>
        <li><a href="#tests">Tests</a></li>
      </ul>
    </li>
    <li><a href="#usage">Usage</a></li>
    <li><a href="#roadmap">Roadmap</a></li>
    <li><a href="#contributing">Contributing</a></li>
    <li><a href="#license">License</a></li>
    <li><a href="#contact">Contact</a></li>
    <li><a href="#acknowledgments">Acknowledgments</a></li>
  </ol>
</details>



<!-- ABOUT THE PROJECT -->
## About The Project

[![A sticker pack, the editor and the preview][product-screenshot]](#usage)

Pick a video, cut out the funny bit, keep the audio if it matters and send it to a chat as a sticker. Mosso takes care of WhatsApp's limits: it resizes, compresses and checks the file size before you save.

* It accepts videos, GIFs and other animated images, and photos.
* Sound can come from the video itself, an audio file or another video.
* Stickers are grouped in packs of up to 30, with a name and author shown in WhatsApp.
* Saved stickers stay editable, because the app keeps the original along with your editor choices.
* All processing happens on the iPhone. There are no accounts and no servers.
* It supports VoiceOver, larger text sizes and Reduce Motion.

The app's interface is in Italian only.

<p align="right">(<a href="#readme-top">back to top</a>)</p>



### How It Works

WhatsApp only accepts stickers that meet exact requirements. These are the values Mosso applies, collected in [`Limits.swift`](Packages/StickerKit/Sources/StickerKit/Limits.swift):

| Item | Limit |
| --- | --- |
| Sticker canvas | 512 × 512 pixels, with a recommended 16-pixel margin |
| Animated sticker | 500 KB, 10 seconds |
| Static sticker | 100 KB |
| Sound | 256 KB, 9.9 seconds |
| Pack | 3 to 30 stickers |
| Emoji | up to 3 per sticker |

To stay within 500 KB, the app creates an animated WebP that redraws only the blocks that change from one frame to the next. It then looks for the mix of frame rate and quality that makes the best use of the available space, starting from 30 frames per second.

Sound is converted to 48 kHz mono Ogg Opus, with its volume evened out and a short fade at each end. The finished pack is handed to WhatsApp through the phone's clipboard, where it expires after 60 seconds.

The code is split in two:

* [`App/`](App) holds the SwiftUI interface, the editor and the pack library.
* [`Packages/StickerKit/`](Packages/StickerKit) reads media, creates WebP and Opus files and prepares the data for WhatsApp. It has its own tests and doesn't depend on the interface.

<p align="right">(<a href="#readme-top">back to top</a>)</p>



### Built With

* [![Swift][Swift-badge]][Swift-url]
* [![SwiftUI][SwiftUI-badge]][SwiftUI-url]
* [![Xcode][Xcode-badge]][Xcode-url]
* [![libwebp][libwebp-badge]][libwebp-url]

<p align="right">(<a href="#readme-top">back to top</a>)</p>



<!-- GETTING STARTED -->
## Getting Started

You build Mosso with Xcode and install it on your own iPhone.

### Prerequisites

* a Mac with Xcode 26 or later
* an iPhone with iOS 26 or later
* WhatsApp installed on the iPhone; stickers with sound need version 2.26.48.23 or later
* an Apple account added to Xcode, to sign the app

### Installation

1. Clone the repo
   ```sh
   git clone https://github.com/skfallin/Mosso.git
   cd Mosso
   ```
2. Open the project. Xcode downloads libwebp, the only external dependency, by itself
   ```sh
   open Mosso.xcodeproj
   ```
3. Select the **Mosso** target, open **Signing & Capabilities** and choose your team. If Xcode says the `app.mosso.ios` identifier is not available, replace it with one of your own.
4. Connect the iPhone, select it as the destination and press **Run**.

The Xcode project is generated from [`project.yml`](project.yml). If you add files or change settings, regenerate it with [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```sh
brew install xcodegen
xcodegen generate
```

### Tests

The tests cover StickerKit and run on a Mac with macOS 26 or later:

```sh
cd Packages/StickerKit
swift test
```

<p align="right">(<a href="#readme-top">back to top</a>)</p>



<!-- USAGE EXAMPLES -->
## Usage

Button names are given as they appear in the app, with a translation.

1. Tap **+** and choose a file from your photo library or the Files app. You can start with a single sticker or create a pack first.
2. In the editor, drag and pinch the image to frame it. Under **Taglio** (Trim), the handles set the start and end while the app estimates how smooth the result will be.
3. Under **Audio**, keep the video's sound, take it from another file or leave the sticker silent. The waveform helps you find the right spot.
4. Under **Dettagli** (Details), add up to 3 emoji and a description for VoiceOver users.
5. Tap **Anteprima** (Preview) to see the sticker in a light or dark chat and check its size, then **Salva** (Save).
6. From the pack, tap **Aggiungi a WhatsApp** (Add to WhatsApp) and confirm.

<table>
  <tr>
    <td align="center"><img src="images/taglio.png" alt="Editor with the timeline and the estimated frames per second" width="200"><br />Trim</td>
    <td align="center"><img src="images/audio.png" alt="Choosing the sound on the waveform" width="200"><br />Audio</td>
    <td align="center"><img src="images/dettagli.png" alt="Emoji and description fields" width="200"><br />Details</td>
    <td align="center"><img src="images/anteprima.png" alt="Chat preview with the size of the animation and sound" width="200"><br />Preview</td>
  </tr>
</table>

To change a saved sticker, touch and hold it and choose **Modifica** (Edit). The same menu lets you share it as a file or delete it. After an edit, add the pack to WhatsApp again.

WhatsApp requires at least 3 stickers per pack. If you have made fewer, Mosso repeats the ones you have until there are 3.

<p align="right">(<a href="#readme-top">back to top</a>)</p>



<!-- ROADMAP -->
## Roadmap

- [x] Stickers from videos, GIFs and photos
- [x] Sound from the video or from a file
- [x] Editing saved stickers

See the [open issues](https://github.com/skfallin/Mosso/issues) for proposed features and known issues.

<p align="right">(<a href="#readme-top">back to top</a>)</p>



<!-- CONTRIBUTING -->
## Contributing

Fixes and ideas are welcome. To report a problem or suggest something, open an issue. To send code:

1. Fork the project
2. Create your branch (`git checkout -b feature/NewFeature`)
3. Run the tests and commit your changes (`git commit -m 'Add NewFeature'`)
4. Push the branch (`git push origin feature/NewFeature`)
5. Open a pull request

<p align="right">(<a href="#readme-top">back to top</a>)</p>

### Top contributors:

<a href="https://github.com/skfallin/Mosso/graphs/contributors">
  <img src="https://contrib.rocks/image?repo=skfallin/Mosso" alt="Mosso contributors" />
</a>



<!-- LICENSE -->
## License

Distributed under the GNU AGPL 3.0. See [`LICENSE`](LICENSE) for the full text.

<p align="right">(<a href="#readme-top">back to top</a>)</p>



<!-- CONTACT -->
## Contact

[@skfallin](https://github.com/skfallin) - [torinz.it](https://torinz.it)

Project Link: [https://github.com/skfallin/Mosso](https://github.com/skfallin/Mosso)

<p align="right">(<a href="#readme-top">back to top</a>)</p>



<!-- ACKNOWLEDGMENTS -->
## Acknowledgments

* [WhatsApp Stickers](https://github.com/WhatsApp/stickers), the official specifications for sticker apps
* [libwebp-Xcode](https://github.com/SDWebImage/libwebp-Xcode), which brings libwebp to Swift Package Manager
* [Big Buck Bunny](https://peach.blender.org/), © Blender Foundation, [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/): the source of the cropped frames shown in the screenshots
* [Best-README-Template](https://github.com/othneildrew/Best-README-Template)

Mosso is an independent project, not affiliated with WhatsApp or Meta.

<p align="right">(<a href="#readme-top">back to top</a>)</p>



<!-- MARKDOWN LINKS & IMAGES -->
[contributors-shield]: https://img.shields.io/github/contributors/skfallin/Mosso.svg?style=for-the-badge
[contributors-url]: https://github.com/skfallin/Mosso/graphs/contributors
[forks-shield]: https://img.shields.io/github/forks/skfallin/Mosso.svg?style=for-the-badge
[forks-url]: https://github.com/skfallin/Mosso/network/members
[stars-shield]: https://img.shields.io/github/stars/skfallin/Mosso.svg?style=for-the-badge
[stars-url]: https://github.com/skfallin/Mosso/stargazers
[issues-shield]: https://img.shields.io/github/issues/skfallin/Mosso.svg?style=for-the-badge
[issues-url]: https://github.com/skfallin/Mosso/issues
[license-shield]: https://img.shields.io/github/license/skfallin/Mosso.svg?style=for-the-badge
[license-url]: https://github.com/skfallin/Mosso/blob/main/LICENSE
[product-screenshot]: images/screenshot.png
[Swift-badge]: https://img.shields.io/badge/Swift-F54A2A?style=for-the-badge&logo=swift&logoColor=white
[Swift-url]: https://www.swift.org/
[SwiftUI-badge]: https://img.shields.io/badge/SwiftUI-0A84FF?style=for-the-badge&logo=swift&logoColor=white
[SwiftUI-url]: https://developer.apple.com/swiftui/
[Xcode-badge]: https://img.shields.io/badge/Xcode-147EFB?style=for-the-badge&logo=xcode&logoColor=white
[Xcode-url]: https://developer.apple.com/xcode/
[libwebp-badge]: https://img.shields.io/badge/libwebp-4285F4?style=for-the-badge&logo=google&logoColor=white
[libwebp-url]: https://github.com/SDWebImage/libwebp-Xcode
