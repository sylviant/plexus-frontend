# PLEXUS Frontend (Flutter)

Mobile and web client of the PLEXUS marketplace.
Buyers and sellers browse products, chat, order and pay in USDT through the PlexusEscrowV2 escrow smart contract on BNB Smart Chain. The user's own wallet signs every payment; the app never holds a key.

- Framework: Flutter (Material 3), one codebase for Android, iOS and Web
- Web deployment: Vercel (served from `build/web`)
- Backend: see `README-backend.md` (base URL in `lib/core/api_config.dart`)

> This README was written from the `lib/` folder only.
> `pubspec.yaml`, `assets/`, `android/`, `ios/`, `web/`, `vercel.json` and the `.arb` localisation sources were **not** available. Anything marked **(to confirm)** comes from that gap.

---

## 1. Tech stack

Packages are inferred from the imports in `lib/` (check versions in `pubspec.yaml`).

| Area | Package |
|---|---|
| State | `provider` (`ChangeNotifier`) |
| Navigation | `go_router` (`StatefulShellRoute` for the bottom bar) |
| HTTP | `http` |
| Real-time | `socket_io_client` |
| Auth | `firebase_auth`, `google_sign_in`, `shared_preferences` |
| Push | `firebase_core`, `firebase_messaging`, `flutter_local_notifications` |
| Blockchain | `web3dart` (calls and reads), `walletconnect_flutter_v2` (phone wallets), browser wallet extension on web; module in `lib/blockchain/v2/` |
| UI | `native_glass_navbar` (iOS 26 style bottom bar), `flutter_staggered_grid_view`, `dash_chat_2` |
| Media / location | `image_picker`, `geolocator`, `geocoding`, `http_parser`, `path` |
| i18n | `flutter_localizations`, `intl` |

---

## 2. Getting started

```bash
flutter pub get
flutter run                      # mobile, uses the production backend by default
flutter run -d chrome            # web
flutter build web                # output in build/web
flutter build apk --release
```

Requirements:
- A Firebase project with the config files for each platform (`google-services.json`, `GoogleService-Info.plist`). The web config is inlined in `main.dart`, and `lib/firebase_options.dart` exists too.
- `assets/logo/logo.png` and `assets/images/pub2.png` must be declared in `pubspec.yaml`. The wallet icons (`assets/wallets/`) and the wallet URL schemes in `AndroidManifest.xml` / `Info.plist` are no longer needed.

To point the app at a local backend, change `serverUrl` in `lib/core/api_config.dart`.

---

## 3. Project structure

```
lib/
  main.dart                    app bootstrap, providers, theme, locale
  firebase_options.dart
  core/
    api_config.dart            backend URL, image URL repair, network error text
    router.dart                all routes + auth redirect
    constants/countries.dart   country codes for delivery country
    models/                    cart_item, ai_product, user_type
    providers/                 auth, user, cart, favorite, category, notification, socket
    services/                  ai_chat_service, notification_service
  blockchain/
    v2/                        PlexusEscrowV2 wallet module (see v2/README.md)
  l10n/                        10 languages + l10n.dart helper
  presentation/
    scaffold_with_nav_bar.dart bottom navigation shell
    screens/                   all screens (see section 6)
    widgets/                   product cards, category list
```

Files to clean up: `lib/Nouveau dossier/` and `lib/Nouveau dossier.zip` (old copies of home, product detail, add product, product card), `presentation/yooy.dart` (empty), `core/models/product_card_widget.dart` (empty), and `presentation/widgets/product_card.dart` vs `product_card_widget.dart` (two similar widgets).

---

## 4. App bootstrap and state

`main.dart`:
1. Initialises date formatting and the language (`L10n.initFromDevice()`).
2. Initialises Firebase (web uses inline options) and local notifications.
3. Starts `MultiProvider` with the providers below.
4. After first frame, if logged in: connects the socket, loads notifications and favorites, registers the FCM token (mobile only).

| Provider | Role |
|---|---|
| `UserProvider` | current user type (`client` or `seller`), decides profile vs seller hub |
| `AuthProvider` | login, signup, Google sign-in (popup on web, `google_sign_in` on mobile), token and user persisted in `SharedPreferences` (`auth_token`, `user_data`), `isAuthenticated = token != null`, FCM token update |
| `CartProvider` | cart items, `rawPrice`, promo percentage, `discountAmount`, `totalPrice` |
| `SocketProvider` | Socket.IO connection, chat messages, incoming notifications |
| `NotificationProvider` | notification list, mark as read |
| `FavoriteProvider` | favorites fetch and toggle |
| `CategoryProvider` | categories fetch |

Theme: light only, primary colour `0xFF1A237E`, secondary `0xFF4A6CF7`, rounded cards and buttons. Some screens (for example order detail) use their own dark palette.

---

## 5. Navigation (`core/router.dart`)

Redirect rule: not logged in goes to `/login`, unless on `/login`, `/signup`, `/verify`, `/forgot-password`, `/reset-password`, `/splash`. Logged in on `/login`, `/signup` or `/splash` goes to `/home`.

Routes **outside** the bottom bar (use these from screens that are themselves outside the shell, otherwise a second shell is created and the screen goes blank):

| Path | Screen |
|---|---|
| `/splash`, `/login`, `/signup`, `/verify`, `/forgot-password`, `/reset-password` | auth |
| `/ai-chat` | AI shopping assistant |
| `/product-view/:id` | product detail (standalone) |
| `/checkout` | payment screen (standalone) |
| `/product-edit` | add/edit product |
| `/order-success/:orderId` | order success |
| `/complete-products` | seller must complete product status and country |
| `/seller/:id` | public seller profile |
| `/dispute` | open a dispute (receives the order as `extra`) |

Routes **inside** the bottom bar (5 branches):

| Branch | Routes |
|---|---|
| Home | `/home`, `/home/product/:id`, `/home/notifications` |
| Categories | `/categories`, `/categories/:name` |
| Cart | `/cart`, `/cart/payment`, `/cart/confirmation` |
| Messages | `/messages`, `/messages/chat/:id` |
| Profile | `/profile` (seller hub or profile), `edit`, `address`, `shipping-config`, `add-product`, `referral`, `orders`, `orders/detail`, `payment-methods`, `favorites` |

---

## 6. Screens

| Group | Screens |
|---|---|
| Auth | splash, login, signup (role choice, KYC photos for sellers), verification code, forgot and reset password |
| Shopping | home, categories, category products, product detail (variants), cart (promo code), favorites, AI chat |
| Checkout | payment (wallet connect + escrow), confirmation, order success |
| Orders | order history, order detail (confirm receipt), dispute (photos + video evidence) |
| Messaging | conversations list, chat (order action bar inside the chat) |
| Seller | seller hub (products, balance), add/edit product (variants, media), shipping config, complete products, seller public profile |
| Account | profile, edit profile, shipping address, payment methods (payout wallets + withdrawal request), referral, notifications |

---

## 7. Talking to the backend

- All URLs come from `ApiConfig` (`baseUrl = <server>/api`, `socketUrl = <server>`).
- `ApiConfig.getImageUrl()` repairs old image URLs (raw IPs, local `uploads/` paths). Cloudinary URLs pass through unchanged.
- Every file imports `package:plexus/core/http_auth.dart as http`. It behaves like `package:http` but adds the login token (`Authorization: Bearer ...`) to requests sent to the PLEXUS API only, including `http.MultipartRequest`. `AuthProvider` keeps `AuthToken.value` up to date. Run `scripts/switch-http-import.sh` once to switch all files.
- Orders: the app sends product ids, quantities, variant, address, country and promo code, plus an `Idempotency-Key` header (one random key per checkout, so a retry or a double tap returns the same order). The server computes every price. Amounts in responses are dollars computed from cents (`totalAmount`, `shippingFee`, `discountAmount`, `balance`).
- Socket events: emits `joinUserRoom`, `joinRoom`, `sendMessage`; listens to `newMessage` and `newNotification` (shows a local notification).
- AI: `AiChatService` posts `{ message, history }` to `/api/ai/chat` (keeps the last 10 messages) and reads `data.message` and `data.products`.
- Conversation id convention: `<buyerId>_<sellerId>`.

---

## 8. Order flow in the UI

1. Buyer picks a product (or the cart), enters a delivery address and country, optionally a promo code (`POST /promo/verify`).
2. Payment screen: connect wallet. The app creates the order (`POST /orders`, product ids and quantities only; the server sets all prices; status `PENDING_PAYMENT`), asks the server for a signed quote (`POST /escrow/orders/:id/quote`), and pays it on the V2 contract (approve USDT for the exact total, then create the order on-chain).
3. The server's V2 listener sees the payment (after 12 confirmations) and sets `PENDING_SHIPPING`. In the chat the seller can **Mark shipped** (tracking saved by `PUT /orders/:id/ship`, then `markShipped` on the contract from the seller's wallet), change the delivery fee once, or cancel with a full refund. A higher delivery fee waits for the buyer's accept (pays only the difference) or decline (full refund).
4. Status `SHIPPED`: buyer sees **Receipt** and **Dispute**.
5. Receipt: `confirmReceipt` on the contract from the buyer's wallet; the contract pays the seller. Without it, the contract releases the payment 14 days after shipping (30 international); the server's keeper sends that call.
6. Dispute: `POST /disputes` (evidence), then `openDispute` on the contract. An admin decides in the admin portal (pay seller, refund, split, return, wrong address); the contract refunds the buyer in full if nobody decides in time. An approved return is handled in the chat: the seller pays the return postage, the buyer ships the item back, the seller confirms or contests.

The chat screen shows the status badge and the action buttons by role, order status and contract state.

Fees: the contract takes 2% of the product price only (not delivery), paid by the seller. A referred buyer gets 20% of that commission back as cashback after delivery, and the referrer 30%; both are withdrawn from the contract.
Old orders without `escrowId` still use `PUT /orders/:id/receive`. `WAITING_BUYER_CONFIRMATION` and `PENDING_ADMIN` are legacy statuses.

---

## 9. Wallet and escrow payment

The app pays through **PlexusEscrowV2** (BSC USDT). The wallet module is `lib/blockchain/v2/`; read `lib/blockchain/v2/README.md`
for the files, the one call a screen makes (`EscrowPaymentFlow.payOrder(orderId)`) and the quote format the backend must sign.
The app never holds a private key. The chain, contract and token come from one setting (`EscrowV2Config`, generated from the
deployment: BSC testnet contract `0x9e7C2F8Fa9BfB341df08A50DA3377B88DB2DC82E`, test USDT `0x21c2Ecb70b260dB100c9ab44592739F4da6C8C14`).

### Screens
- `PaymentScreen` and `OrderDetailScreen` pay and confirm receipt through `EscrowSession` (one wallet connection for the app: MetaMask on web, WalletConnect on a phone).
- `ChatScreen`: shipping, delivery-fee change, seller cancel, and the return steps, all through the contract.
- `DisputeScreen`: uploads the evidence, then opens the dispute on the contract.
- `PaymentMethodsScreen`: the escrow balance card (`EscrowBalancesCard`) shows what the contract holds for the connected wallet (sales earnings, refunds, rewards) with a withdraw button for each. Rewards need the identity check done by an admin.

---

## 10. Localisation

- 10 languages: fr, en, es, it, de, pt, nl, ja, zh, ar (`lib/l10n/app_localizations_*.dart`).
- `L10n` picks the phone language; if unsupported, French-speaking countries fall back to French, others to English. The region is kept for date and number formats.
- Access strings through the global `l10n` getter. `main.dart` rebuilds the tree when the locale changes.
- There are no `.arb` files: the Dart files are edited by hand. To add a text, declare it in `app_localizations.dart` and add it to each of the 10 language files.
- Some texts are still hard-coded French or English (for example the `LITIGE` label and the `PAIEMENT` section title).

---

## 11. Deployment (web)

- Build: `flutter build web`, deploy the `build/web` folder to Vercel.
- A single `vercel.json` using `rewrites` to `/index.html` is required (two conflicting `vercel.json` files caused a blank screen before).
- Firebase web needs the correct `clientId` in `firebase_options.dart` for Google sign-in (a missing one caused 401 errors).
- Add the Vercel domain to the backend `allowedOrigins` and to the Firebase authorised domains.

---

## 12. Known issues and technical debt

- WalletConnect from a phone has not been tried with a real device; the browser wallet (MetaMask) path has. `walletconnect_flutter_v2` is deprecated in favour of Reown AppKit.
- Hard-coded values: WalletConnect project id (overridable with `--dart-define=WC_PROJECT_ID`), Firebase web options. The chain, contract, token and RPC come from `EscrowV2Config` (generated from the deployment, overridable with `--dart-define`).
- Each screen still builds its own `http` call (no timeout, little error handling). The token is added by `http_auth.dart`.
- Prices are USD in the catalogue and USDT is treated as one dollar. Define one currency model.
- `print()` statements in providers; replace with a logger.
- Large screens (`home_screen`, `add_product_screen`, `cart_screen`, `chat_screen`) mix UI, API and business logic. Extract repositories and view models.
- Duplicated or dead code (see section 3).
- Tests exist for the wallet module (`flutter test test/blockchain`) and the cart; 62 tests in all.

---

## 13. Suggested next steps

1. Pay a test order from the app end to end on BSC testnet (pay, ship, receive, withdraw), plus a delivery-fee change, a dispute and a return.
2. Try WalletConnect from a phone.
3. Handle an expired login (401) by sending the user to the login screen.
4. Clean the repository (section 3) and add tests for cart, pricing and order status logic.
