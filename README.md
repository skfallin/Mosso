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
    <img src="images/logo.png" alt="Icona di Mosso" width="80" height="80">
  </a>

<h3 align="center">Mosso</h3>

  <p align="center">
    App per iPhone che trasforma video, GIF e foto in sticker per WhatsApp, anche con il suono.
    <br />
    <a href="#come-funziona"><strong>Leggi come funziona »</strong></a>
    <br />
    <br />
    <a href="#uso">Guarda le schermate</a>
    &middot;
    <a href="https://github.com/skfallin/Mosso/issues/new?labels=bug">Segnala un bug</a>
    &middot;
    <a href="https://github.com/skfallin/Mosso/issues/new?labels=enhancement">Proponi una funzione</a>
  </p>
</div>



<!-- TABLE OF CONTENTS -->
<details>
  <summary>Indice</summary>
  <ol>
    <li>
      <a href="#il-progetto">Il progetto</a>
      <ul>
        <li><a href="#come-funziona">Come funziona</a></li>
        <li><a href="#realizzato-con">Realizzato con</a></li>
      </ul>
    </li>
    <li>
      <a href="#per-iniziare">Per iniziare</a>
      <ul>
        <li><a href="#prerequisiti">Prerequisiti</a></li>
        <li><a href="#installazione">Installazione</a></li>
        <li><a href="#test">Test</a></li>
      </ul>
    </li>
    <li><a href="#uso">Uso</a></li>
    <li><a href="#roadmap">Roadmap</a></li>
    <li><a href="#contribuire">Contribuire</a></li>
    <li><a href="#licenza">Licenza</a></li>
    <li><a href="#contatti">Contatti</a></li>
    <li><a href="#ringraziamenti">Ringraziamenti</a></li>
  </ol>
</details>



<!-- ABOUT THE PROJECT -->
## Il progetto

[![Un pacchetto di sticker, l'editor e l'anteprima][product-screenshot]](#uso)

Scegli un video, tagli il pezzo che fa ridere, tieni l'audio se serve e lo mandi in chat come sticker. Mosso pensa ai limiti di WhatsApp: ridimensiona, comprime e controlla il peso prima che tu salvi.

* Accetta video, GIF e altre immagini animate, foto.
* Il suono può arrivare dal video stesso, da un file audio o da un altro video.
* Gli sticker si raccolgono in pacchetti da 30 al massimo, con nome e autore visibili in WhatsApp.
* Ogni sticker resta modificabile: l'app conserva l'originale insieme alle scelte fatte nell'editor.
* L'elaborazione avviene sull'iPhone. Non ci sono account né server.
* L'interfaccia è in italiano e supporta VoiceOver, i caratteri ingranditi e la riduzione del movimento.

<p align="right">(<a href="#readme-top">torna su</a>)</p>



### Come funziona

WhatsApp accetta solo sticker che rispettano misure precise. Questi sono i valori che Mosso applica, raccolti in [`Limits.swift`](Packages/StickerKit/Sources/StickerKit/Limits.swift):

| Elemento | Limite |
| --- | --- |
| Area dello sticker | 512 × 512 pixel, con 16 pixel di margine consigliato |
| Sticker animato | 500 KB, 10 secondi |
| Sticker fermo | 100 KB |
| Suono | 256 KB, 9,9 secondi |
| Pacchetto | da 3 a 30 sticker |
| Emoji | fino a 3 per sticker |

Per restare nei 500 KB l'app crea un WebP animato in cui ridisegna soltanto i blocchi che cambiano da un fotogramma all'altro. Poi cerca la combinazione di fluidità e qualità che sfrutta meglio lo spazio disponibile, da 30 fotogrammi al secondo in giù.

Il suono diventa Ogg Opus mono a 48 kHz, con il volume uniformato e una breve dissolvenza ai bordi. Il pacchetto finito passa a WhatsApp attraverso gli appunti del telefono, che si svuotano dopo 60 secondi.

Il codice è diviso in due parti:

* [`App/`](App) contiene l'interfaccia SwiftUI, l'editor e la libreria dei pacchetti.
* [`Packages/StickerKit/`](Packages/StickerKit) legge i media, crea WebP e Opus e prepara i dati per WhatsApp. Ha i suoi test e non dipende dall'interfaccia.

<p align="right">(<a href="#readme-top">torna su</a>)</p>



### Realizzato con

* [![Swift][Swift-badge]][Swift-url]
* [![SwiftUI][SwiftUI-badge]][SwiftUI-url]
* [![Xcode][Xcode-badge]][Xcode-url]
* [![libwebp][libwebp-badge]][libwebp-url]

<p align="right">(<a href="#readme-top">torna su</a>)</p>



<!-- GETTING STARTED -->
## Per iniziare

Mosso si compila con Xcode e si installa sul proprio iPhone.

### Prerequisiti

* un Mac con Xcode 26 o successivo
* un iPhone con iOS 26 o successivo
* WhatsApp installato sull'iPhone; per gli sticker con suono serve la versione 2.26.48.23 o una più recente
* un account Apple aggiunto a Xcode, per firmare l'app

### Installazione

1. Clona il repository
   ```sh
   git clone https://github.com/skfallin/Mosso.git
   cd Mosso
   ```
2. Apri il progetto. Xcode scarica da solo libwebp, l'unica dipendenza esterna
   ```sh
   open Mosso.xcodeproj
   ```
3. Seleziona il target **Mosso**, apri **Signing & Capabilities** e scegli il tuo team. Se Xcode segnala che l'identificativo `app.mosso.ios` non è disponibile, sostituiscilo con uno tuo.
4. Collega l'iPhone, selezionalo come destinazione e premi **Run**.

Il progetto Xcode è generato da [`project.yml`](project.yml). Se aggiungi file o cambi le impostazioni, rigeneralo con [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```sh
brew install xcodegen
xcodegen generate
```

### Test

I test riguardano StickerKit e girano sul Mac, con macOS 26 o successivo:

```sh
cd Packages/StickerKit
swift test
```

<p align="right">(<a href="#readme-top">torna su</a>)</p>



<!-- USAGE EXAMPLES -->
## Uso

1. Tocca **+** e scegli un file dalla libreria foto o dall'app File. Puoi partire da uno sticker singolo oppure creare prima un pacchetto.
2. Nell'editor trascina e pizzica l'immagine per inquadrarla. In **Taglio** le maniglie decidono inizio e fine, mentre l'app stima quanto sarà fluido il risultato.
3. In **Audio** scegli se tenere il suono del video, prenderlo da un altro file o lasciare lo sticker muto. L'onda aiuta a trovare il punto giusto.
4. In **Dettagli** aggiungi fino a 3 emoji e una descrizione per chi usa VoiceOver.
5. Tocca **Anteprima** per vedere lo sticker in una chat chiara o scura e controllarne il peso, poi **Salva**.
6. Dal pacchetto tocca **Aggiungi a WhatsApp** e conferma.

<table>
  <tr>
    <td align="center"><img src="images/taglio.png" alt="Editor con la linea del tempo e la stima dei fotogrammi al secondo" width="200"><br />Taglio</td>
    <td align="center"><img src="images/audio.png" alt="Scelta del suono sull'onda audio" width="200"><br />Audio</td>
    <td align="center"><img src="images/dettagli.png" alt="Campi per le emoji e la descrizione" width="200"><br />Dettagli</td>
    <td align="center"><img src="images/anteprima.png" alt="Anteprima in chat con il peso di animazione e suono" width="200"><br />Anteprima</td>
  </tr>
</table>

Per cambiare uno sticker già salvato tienilo premuto e scegli **Modifica**. Dallo stesso menu puoi condividerlo come file o eliminarlo. Dopo una modifica il pacchetto va aggiunto di nuovo a WhatsApp.

WhatsApp chiede almeno 3 sticker per pacchetto: se ne hai fatti meno, Mosso ripete quelli che ci sono fino ad arrivare a 3.

<p align="right">(<a href="#readme-top">torna su</a>)</p>



<!-- ROADMAP -->
## Roadmap

- [x] Sticker da video, GIF e foto
- [x] Suono dal video o da un file
- [x] Modifica degli sticker già salvati
- [ ] Correggere l'errore «Non riesco a leggere i fotogrammi del video», che compare con i video la cui traccia non parte esattamente da zero

Le altre proposte e i problemi noti sono nelle [issue aperte](https://github.com/skfallin/Mosso/issues).

<p align="right">(<a href="#readme-top">torna su</a>)</p>



<!-- CONTRIBUTING -->
## Contribuire

Correzioni e idee sono benvenute. Per un problema o una proposta basta aprire una issue; se vuoi mandare del codice:

1. Fai un fork del progetto
2. Crea un branch (`git checkout -b feature/NuovaFunzione`)
3. Esegui i test e fai il commit (`git commit -m 'Aggiunge NuovaFunzione'`)
4. Pubblica il branch (`git push origin feature/NuovaFunzione`)
5. Apri una pull request

<p align="right">(<a href="#readme-top">torna su</a>)</p>

### Chi ha contribuito

<a href="https://github.com/skfallin/Mosso/graphs/contributors">
  <img src="https://contrib.rocks/image?repo=skfallin/Mosso" alt="Contributori di Mosso" />
</a>



<!-- LICENSE -->
## Licenza

Mosso è distribuito con licenza GNU AGPL 3.0. Il testo completo è in [`LICENSE`](LICENSE).

<p align="right">(<a href="#readme-top">torna su</a>)</p>



<!-- CONTACT -->
## Contatti

[@skfallin](https://github.com/skfallin) - [torinz.it](https://torinz.it)

Link del progetto: [https://github.com/skfallin/Mosso](https://github.com/skfallin/Mosso)

<p align="right">(<a href="#readme-top">torna su</a>)</p>



<!-- ACKNOWLEDGMENTS -->
## Ringraziamenti

* [WhatsApp Stickers](https://github.com/WhatsApp/stickers), le specifiche ufficiali per le app di sticker
* [libwebp-Xcode](https://github.com/SDWebImage/libwebp-Xcode), che porta libwebp in Swift Package Manager
* [Big Buck Bunny](https://peach.blender.org/), © Blender Foundation, [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/): da qui vengono i fotogrammi, ritagliati, che si vedono nelle schermate
* [Best-README-Template](https://github.com/othneildrew/Best-README-Template)

Mosso è un progetto indipendente, non affiliato a WhatsApp o Meta.

<p align="right">(<a href="#readme-top">torna su</a>)</p>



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
