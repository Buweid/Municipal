# Muscat Municipality Reporting System — Group 15

A mobile app that lets citizens report municipal issues in Muscat (e.g. damaged roads, waste, lighting) with a photo and map location, and lets municipality staff and admins track, assign and resolve them. Includes an AI assistant chatbot.

## Tech stack

- **Flutter** (Dart) — cross-platform app
- **Firebase** — Authentication, Cloud Firestore, Cloud Functions
- **Cloudinary** — image uploads
- **OpenStreetMap** — maps and issue locations
- **Groq AI** — chatbot / AI features

## How to run

1. Install Flutter and run `flutter pub get`.
2. Copy the example env file and add your Groq API key:
   ```sh
   cp env.example.json env.json
   ```
   Edit `env.json` and replace `your_key_here` with your key. `env.json` is git-ignored — never commit it.
3. Run the app:
   ```sh
   flutter run --dart-define-from-file=env.json
   ```
