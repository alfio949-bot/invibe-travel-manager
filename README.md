# InVibe Travel Manager

Gestionale web per viaggi di gruppo: pratiche, partecipanti, servizi, rate e incassi bancari.

## Funzioni
- Accesso diretto alla dashboard, nessun login
- Import pratica da file JSON (o pulsante demo)
- Import movimenti bancari da CSV (o pulsante demo)
- Attribuzione automatica dei bonifici alle rate
- Reset completo del database demo
- Dati persistiti su database (Base44) e ricaricabili

## Stack
- Frontend: HTML/CSS/JS vanilla in un unico file (`index.html`), nessuna dipendenza esterna
- Backend: funzione serverless `invibeData` (Base44) con CRUD sulle entita Practices, Participants, Services, Installments, Payments
