# Przesył

Przesyłanie plików, zdjęć i tekstu między Twoimi urządzeniami w tej samej sieci
(Mac ⇄ Windows, później iPhone i Android). Bez kont: urządzenia łączysz raz,
6-cyfrowym kodem. Całe połączenie jest szyfrowane (TLS z przypiętymi certyfikatami).

Plan projektu: [PLAN.md](PLAN.md).

## Jak używać
1. Uruchom Przesył na obu urządzeniach (w tej samej sieci Wi‑Fi/LAN).
2. Na urządzeniu A kliknij **Pokaż kod parowania**.
3. Na urządzeniu B znajdź A w sekcji **W pobliżu**, kliknij **Paruj** i wpisz kod.
   (Jeśli A się nie pojawia, użyj **Paruj przez adres IP**: adres jest w oknie z kodem.)
4. Wybierz urządzenie z listy i przeciągnij pliki albo wpisz tekst.

Odebrane pliki najpierw można obejrzeć (zdjęcia i pliki tekstowe w aplikacji, PDF i inne
w podglądzie systemu), a na stałe zapisać przyciskiem **Zapisz**: na komputerze do
`Pobrane/Przesyl`, na iPhonie zdjęcia do Zdjęć, a resztę do Pliki → Przesyl → Odebrane.
Niezapisane pliki znikają po zamknięciu aplikacji. Przełącznik „Zapisuj odebrane pliki od razu”
wyłącza podgląd.

## Wspólny schowek
Włączony domyślnie (przełącznik „Wspólny schowek”). Na komputerze wystarczy skopiować tekst,
a po chwili można go wkleić na innym sparowanym urządzeniu w tej samej sieci. iPhone odbiera
schowek, gdy aplikacja jest otwarta, a swój wysyła przyciskiem „Wyślij mój schowek”
(iOS nie pozwala czytać schowka w tle).

## Praca w tle i skrzynka nadawcza
- **Mac/PC:** zamknięcie okna chowa Przesył do paska menu (macOS) lub zasobnika obok zegara
  (Windows). Aplikacja uruchamia się z komputerem (przełącznik „Uruchamiaj z komputerem”)
  i pokazuje powiadomienia o odebranych wiadomościach.
- **Skrzynka nadawcza:** wiadomości i pliki do niedostępnego urządzenia (np. zamkniętej
  aplikacji na iPhonie) czekają z oznaczeniem „czeka na dostarczenie” i dochodzą same, gdy
  urządzenie się pojawi. iPhone po otwarciu aplikacji od razu daje znać, że jest dostępny.

## Budowanie
Wymaga Fluttera 3.50 lub nowszego.

```bash
flutter pub get
flutter test            # testy rdzenia (parowanie, przesyłanie, bezpieczeństwo)
flutter run -d macos    # uruchomienie na Macu
flutter build macos     # wersja do zainstalowania: build/macos/Build/Products/Release/Przesyl.app
flutter build windows   # na komputerze z Windows: build/windows/x64/runner/Release/
```

## Budowa kodu
- `lib/core/` — protokół, tożsamość/certyfikaty, serwer i klient (czysty Dart, testowany w `test/`).
- `lib/services/discovery.dart` — wyszukiwanie urządzeń przez Bonjour/mDNS.
- `lib/app_state.dart` — stan aplikacji.
- `lib/ui/` — interfejs.

Inspiracja: [LocalSend](https://github.com/localsend/localsend) (pomysł na wykrywanie
w sieci i HTTPS). Kod Przesyłu jest napisany od zera.
