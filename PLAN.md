# Aplikacja do przesyłania plików Mac ⇄ Windows: plan (wersja robocza)

## Założenia (z rozmowy, 10.12.2026)
- Przesyłanie w obie strony: pliki (PDF, Excel itp.), tekst, zdjęcia.
- Tylko sieć lokalna (ta sama sieć Wi‑Fi/LAN); przesyłanie przez internet pominięte (decyzja 10.12.2026).
- Bez kont: urządzenia łączymy jednorazowo kodem (parowanie), potem pamiętają się nawzajem.
- Obowiązkowo: wspólny schowek tekstu i automatyczna synchronizacja folderów.
- Najpierw Mac i Windows, później iOS i Android.
- Wygoda: okno do przeciągania plików, ikonka w pasku menu / zasobniku, wspólny schowek tekstu.
- Brak istniejącego kodu; wszystko zapisujemy w folderze projektu.

## Technologia (propozycja)
Flutter (Dart): jedna baza kodu na macOS, Windows, a później iOS i Android.
Tego samego używa LocalSend, więc łatwo podglądać rozwiązania.

## Plan
1. **Fundament i przesyłanie w sieci lokalnej (Mac + Windows).** Projekt Flutter, wykrywanie urządzeń w sieci, parowanie kodem (bez kont), szyfrowane przesyłanie plików, zdjęć i tekstu, okno z przeciąganiem plików.
2. **iPhone.** Ta sama podstawa na iOS, wysyłanie przez „Udostępnij”, zapis do Galerii/Plików. Instalacja za darmo z Xcode (Apple ID, odnawianie co 7 dni).
3. **Wspólny schowek.** Kopiujesz na jednym urządzeniu, wklejasz na drugim; na komputerach w tle (ikonka w pasku menu / zasobniku), na iPhonie przy otwartej aplikacji.
4. **Automatyczna synchronizacja folderów.** Wybrane foldery na Macu i PC (na iPhonie folder aplikacji w Plikach), plus powiadomienia, historia i autostart.
Android później, na tej samej bazie kodu.

## Na później
- Przesyłanie przez internet: najprościej przez darmowy Tailscale (Przesył zapamiętuje adres 100.x), alternatywnie własny serwer pośredniczący. Na razie zostajemy przy sieci domowej (decyzja 10.12).
- Android.

## Kolejność dalej (ustalona 10.12)
1. Test na Windowsie (Mac ↔ Windows ↔ iPhone), gdy będzie dostęp do PC.
2. Synchronizacja folderów (punkt 4 planu).
3. Dopracowanie: podpowiedź w aplikacji, gdy powiadomienia są wyłączone; wysyłanie kilku plików naraz z iPhone'a; drobne poprawki wyglądu.

## Inspiracja: LocalSend
Co możemy wziąć:
- Pomysł na protokół: wykrywanie urządzeń w sieci (multicast) i przesyłanie przez HTTPS.
- Wygląd i przebieg: lista urządzeń, przeciągnij plik, „akceptuj/odrzuć” po drugiej stronie.
- Kod jest otwarty (licencja Apache 2.0), więc fragmenty można wykorzystać z podaniem źródła.

Czego LocalSend nie robi i musimy dodać sami:
- Wspólnego schowka synchronizowanego na bieżąco.
- Stałego parowania urządzeń kodem.
- Automatycznej synchronizacji folderów.

Ograniczenia, których się nie obejdzie:
- Synchronizacja i schowek działają tylko, gdy oba urządzenia są w tej samej sieci; zmiany zrobione w innym miejscu przeniosą się po powrocie do domu.
- Konflikty w synchronizacji: jeśli ten sam plik zmienisz na obu komputerach, zanim się zsynchronizują, zachowamy obie wersje (druga z dopiskiem w nazwie).
- Na iOS aplikacja nie może czytać schowka ani odbierać plików w tle; tam schowek będzie działał tylko przy otwartej aplikacji.
- iPhone za darmo: instalacja z Xcode przez darmowe Apple ID, aplikacja działa 7 dni, potem ponowne wgranie (1 klik w Xcode). Stała instalacja wymagałaby konta Apple Developer (99 USD/rok), z którego rezygnujemy.
- Bez podpisu aplikacji macOS i Windows pokażą ostrzeżenie przy pierwszym uruchomieniu (da się to ominąć ręcznie).
