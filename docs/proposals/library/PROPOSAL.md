# FlowPen — Kütüphane ve uygulama kabuğu için öneriler

Kapsam: kütüphane (ana ekran), sidebar, defter kartları, “Continue”, arama, sıralama, yeni defter, içe aktarma, defter yönetimi, ilk açılış, ayarlar, boş durumlar, dark mode ve Split View.
Kaynak: `docs/DESIGN.md` (“Study Paper”) ve `docs/screens/10–14*.png`. Bu belge yalnızca **öneridir**; uygulama kodu değiştirilmedi.

Mockup'lar (iPad 11", 834 × 1194 @2x; gerektiği yerde landscape 1194 × 834 ve Split View 507 pt):

| Dosya | İçerik |
|---|---|
| `01-library-home.png` | Önce/sonra: portrait ana ekran |
| `02-tiles-dark.png` | Kart anatomisi, kapak modu, liste görünümü, dark mode önce/sonra |
| `03-new-notebook.png` | Önce/sonra: yeni defter (alert → New butonuna bağlı popover) |
| `04-import-drop.png` | Split View'da Files'tan konuya sürükle-bırak |
| `05-manage-splitview.png` | Landscape seç modu + toplu işlemler + sidebar; 507 pt Split View |
| `06-settings.png` | Önce/sonra: iki sütunlu Ayarlar, Storage & Backup |

Tasarım kuralları korunuyor: kağıt zemin, ink siyah, 1 pt opak çizgiler, Fraunces sadece başlıklarda, **kobalt sadece AI** (karttaki AI sayacı, ayarlardaki AI kategorisi ve depolamadaki “AI answers” dilimi), gradient ve blur yok, ortalanmış popup yok.

---

## Özet sıralama (etkiye göre)

| # | Öneri | Efor | Risk | Mockup |
|---|---|---|---|---|
| 1 | Portrait-first ana ekran: sidebar gizli, konu sekmeleri, satır içi arama | M | Düşük | 01 |
| 2 | Ayırt edilebilir, sabit ritimli defter kartları | S–M | Düşük | 01, 02 |
| 3 | Ortalanmış alert'leri kaldırmak (yeniden adlandırma, silme, yeni konu) | M | Düşük | 03, 05 |
| 4 | Yeni defter popover'ı: kağıt şablonu, konu, kapak, içe aktarma kaynakları | M–L | Orta | 03 |
| 5 | Seç modu, toplu işlemler, sürükleyerek taşıma, Recently Deleted | M | Orta | 05 |
| 6 | İçe aktarma: konuya bırakma, çoklu PDF, Scan/Photos, share sheet | M–L | Orta | 04 |
| 7 | “Kaldığın yerden” rafı: gerçek son sayfa ve ilerleme | S | Düşük | 01 |
| 8 | Tek sıralama noktası, ızgara/liste görünümü, filtre | S | Düşük | 01, 02 |
| 9 | Dark mode düzeltmeleri | S | Düşük | 02 |
| 10 | Ayarları yeniden yapılandırma + Storage & Backup | M (yedek/iCloud L) | Orta | 06 |
| 11 | Dar genişlik / Split View düzeni | S–M | Düşük | 05 |
| 12 | İlk açılış, boş durumlar ve açılıştan kütüphaneye geçiş | S–M | Düşük | — |

---

## 1. Portrait-first ana ekran — M · düşük risk
**Ekranda görülen sorun (10, 13, 14):** Sidebar portrait'ta sürekli açık ve 834 pt'lik ekranın ~250 pt'sini kaplıyor. Bu durum DESIGN §5 ile çelişiyor (portrait'ta sidebar kapalı, konu sekmeleri görünür olmalı). Izgara 4 küçük karta sıkışıyor ve ekranın alt %45'i boş kalıyor. Araç çubuğundaki arama ikonu ile `↑↓` ikonu, aşağıdaki “Sort:” menüsüyle aynı işi yapıyor.

**Öneri:**
- Portrait'ta `NavigationSplitView` sütun görünürlüğü `.detailOnly` ile başlasın; sidebar `panel-left` ile overlay olarak açılsın. Landscape'te sidebar görünür kalsın.
- Başlığın altında tam genişlikte arama alanı (“Defterlerde, sayfalarda ve el yazısında ara / Search notebooks, pages and handwriting”, ⌘K) ve onun altında konu sekmeleri olsun: “Tümü / All 12 · Son açılanlar / Recent · ■ Math · ■ Chemistry …  +”.
- Araç çubuğunda yalnızca “Seç / Select” ve Ayarlar kalsın. Arama ve sıralama ikonları kaldırılsın.
- Kartlar 182 pt'ye büyüsün. 4 sütun korunur, ızgara ekranı doldurur.

**Neden:** Notability ve GoodNotes'ta portrait'ta içerik tam genişlikte gösterilir. Belge zaten bu davranışı tarif ediyor. Kazanılan genişlik doğrudan önizleme okunabilirliği demek.

## 2. Ayırt edilebilir, sabit ritimli defter kartları — S–M · düşük risk
**Sorun:** Ekran görüntülerinde dört kartın dördü de aynı “Calculus I” ilk sayfasını gösteriyor. Örnek veri aynı PDF'ten üretilmiş olabilir; yine de bu, kapak rengi dışında kartları ayırt edecek bir şey olmadığını gösteriyor. Konusu olan kartlarda eyebrow (“CHEMISTRY”) başlığın üstüne eklendiği için önizlemeler ~9 pt aşağı kayıyor ve satır hizası bozuluyor (10 ve 14'te açıkça görülüyor). Sol alttaki renkli ikon rozeti ile “14 PP” rozeti önizlemenin üstünü kapatıyor.

**Öneri (02 anatomi):**
- Önizleme sabit 3:4 kutuda dursun, sayfa alt kenara hizalansın. Landscape PDF'ler letterbox ile gösterilsin.
- Konu rengi önizlemenin sol kenarında 6 pt **sırt** olarak yer alsın. İkon ve sayfa sayısı rozetleri önizlemeden kalksın.
- Önizlemenin altında 2 pt **okuma ilerlemesi** çizgisi olsun (p. 88 / 240).
- Başlık tek satır olsun ve kesilsin. Meta satırı “■ Konu · tarih” biçiminde olsun, sağında yalnızca AI soru sayısı kobalt nib ile dursun. Böylece bütün kartlar aynı yükseklikte olur.
- Arkadaki “ek sayfa” gölgesi yalnızca çok sayfalı defterlerde görünsün.
- “Library previews: Covers” ayarı aynı ritmi korusun: kitap bezi kapak + ilerleme + meta.
- UI test seed'i farklı PDF'ler üretsin. Bu, ekran görüntüleriyle tasarım değerlendirmesinin güvenilir olması için gerekli.

## 3. Ortalanmış alert'leri kaldırmak — M · düşük risk
**Sorun (kod incelemesi, `LibraryView.swift`):** “New Notebook”, “Rename Notebook”, “New Subject” ve “Delete notebook?” `.alert` olarak açılıyor. Hepsi ekranı karartan, ortalanmış popup'lar. Sahibinin “ortada popup yok” kuralına aykırılar (03, solda).

**Öneri:**
- **Yeniden adlandır / Rename:** Kart başlığına dokununca (veya context menu'den seçilince) başlık yerinde `TextField` hâline gelsin. Return ile kaydedilsin, Esc ile iptal edilsin.
- **Sil / Delete:** Onay alert'i olmasın. Defter “Son silinenler / Recently Deleted”e taşınsın ve üstte `StatusBanner` çıksın: “Defter silindi · **Geri al**”. 30 gün sonra kalıcı olarak silinsin.
- **Yeni konu / New Subject:** Sidebar'da ya da sekme satırının sonunda satır içi bir alan açılsın, rengi kapak paletinden seçilsin.
- Color & Icon sayfası tam ekran kapak olmaktan çıksın. Karta bağlı bir popover olsun (11'de ekranın %70'i boş duruyor).

## 4. Yeni defter popover'ı — M–L · orta risk
**Sorun:** Yeni defter oluştururken sadece isim isteniyor. Kağıt türü, kapak ve konu sonradan üç ayrı menüden ayarlanıyor. Rakiplerdeki ana akış ise “şablon seç → yaz”.

**Öneri (03, sağda):** “New” butonuna bağlı popover, ok butonu işaret ediyor. Ekran karartılmaz.
- İsim alanı otomatik doldurulsun (“Chemistry — Lecture 11”, son defterin adına göre numara artırılır).
- **Kağıt / Paper:** Boş/Blank, Çizgili/Lined, Kareli/Grid, Noktalı/Dotted, Cornell, Milimetrik/Graph. Ayrıca Boyut (A4/Letter · Portrait/Landscape) ve sayfa sayısı stepper'ı.
- **Konu / Subject** çipleri. **Kapak / Cover** rengi konudan gelir ama değiştirilebilir.
- Altta tek birincil eylem: “Defteri oluştur / Create notebook”.
- **Ya da içe aktar / Or import:** Files (PDF) · Scan (VisionKit belge tarama) · Photos · Paste.
- Son seçilen kağıt varsayılan olarak hatırlansın (Ayarlar › Library'de de görünsün).

**Risk:** Şablon sayfalarının çizimi (vektör arka plan) ve sayfa ekleme davranışı editörü de etkiler. İlk sürüm Boş, Çizgili, Kareli ve Noktalı ile sınırlanabilir.

## 5. Seç modu, toplu işlemler, sürükleyerek taşıma — M · orta risk
**Sorun:** Bütün yönetim işlemleri tek tek long-press menüsünden yapılıyor. Çoklu seçim, çoğaltma ve favori yok. Sidebar'da “Recent”in sayısı “All” ile aynı (4/4), yani bilgi vermiyor. Konusuz defterlerin ve çöp kutusunun bir yeri yok.

**Öneri (05, landscape):**
- “Seç / Select” ile seç modu açılsın. Başlık “3 seçildi / 3 selected” olsun. Seçili kartlar 2 pt ink halka ve dolu onay dairesiyle gösterilsin. Pencil ile kutu çizerek ya da parmakla kaydırarak çoklu seçim yapılabilsin.
- Altta floating chrome eylem çubuğu: **Taşı… / Move to…**, **Favori / Favorite**, **Çoğalt / Duplicate**, **Dışa aktar / Export**, **Sil / Delete** (danger rengi). Ortalanmış modal yok.
- Seçili yığın sidebar'daki konuya veya portrait'ta konu sekmesine sürüklenip bırakılabilsin.
- Sidebar şöyle olsun: All Notebooks · Recent · **Favorites** · **Unfiled / Konusuz** · Subjects (+) · en altta **Recently Deleted** (“30 gün sonra kalıcı silinir”). “Recent” sayısı gösterilmesin.
- Context menu'ye Duplicate, Favorite ve “Show in subject” eklensin.

## 6. İçe aktarma akışları — M–L · orta risk
**Sorun:** `.dropDestination` var ama hedef yalnızca ızgara. Hangi konuya ekleneceği ve kaç dosyanın işlendiği görünmüyor. İçe aktarma hataları alert ile gösteriliyor.

**Öneri (04):**
- Pencereye sürüklerken içeriğin çevresinde sakin bir kesikli çerçeve ve altta hedefi söyleyen bir banner görünsün: “Chemistry'ye eklemek için bırak / Drop to add to Chemistry”. Konu sekmesi ya da sidebar satırı hover'da ink dolguyla vurgulansın.
- Birden çok PDF bırakılınca her biri hemen yer tutucu kart olarak görünsün, sayfa sayısı işlendikçe dolsun.
- Share extension: Safari, Mail ve Files'tan “FlowPen'e aktar”, konu seçimi uzantının içinde yapılsın. İşlem bitince banner: “Eklendi · Aç · Geri al”.
- Scan (VisionKit) ve Photos kaynakları, 4. öneriyle aynı yerden açılsın.
- Hata durumunda alert yerine banner kullanılsın: “Bu PDF açılamadı — parola korumalı” + “Ayrıntı”.

## 7. “Kaldığın yerden” rafı — S · düşük risk
**Sorun:** Continue kartı tek bir defter gösteriyor, önizlemesi 1. sayfa ve “Page 1 of 14” yazıyor. Kart ızgaradaki ilk defteri tekrar ediyor ve 120 pt dikey yer kaplıyor.

**Öneri (01):** Son açılan 3 defter için kompakt kartlar (92 pt). Her kartta son açılan **gerçek sayfanın** küçük resmi, “2 sa önce · p. 47 / 120” ve ilerleme çizgisi olsun. Dokununca doğrudan o sayfa açılsın. Split View'da tek karta insin. Hiç defter yoksa raf gizlensin.

## 8. Tek sıralama noktası, ızgara/liste, filtre — S · düşük risk
**Öneri:** Sıralama yalnızca bölüm başlığındaki “Sıralama: Son açılan ▾ / Sort: Recently opened” menüsünde olsun. Seçenekler: Son açılan, İsim, Oluşturma tarihi, Konu (konuya göre gruplu bölümler). Yanına ızgara/liste anahtarı gelsin. Liste satırı: küçük resim, başlık, konu · tarih, AI sayısı, “p. 47 / 120” ve ilerleme, `…` menüsü (02). Liste, 30'dan fazla defteri olan öğrenciler için daha yoğun bir görünüm sağlar.

## 9. Dark mode düzeltmeleri — S · düşük risk
**Sorun (13):** Birincil “New” butonu ve Continue oku dark modda `accent` Stone `#8A8478` dolgulu. Beyaz metinle kontrastı düşük (3.7:1, küçük metin için AA eşiği 4.5:1) ve görünüşü bulanık, gri. Kütüphanenin en önemli eylemi en sönük öğe hâline geliyor.

**Öneri (02, sağda):** Dark modda birincil buton **paper-white** `#EDEAE3` dolgulu, metin `#111112` olsun. Bunun için `accentStrong` gibi yeni bir token tanımlanabilir. Stone sadece seçili/pressed zeminlerde kalsın. Sayfa önizlemeleri “dimmed paper” `#E9E5DC` olsun (bugünkü gri `#E6E4DE` daha soğuk duruyor). Kart çizgileri `rule` `#323236`, 2 pt bölüm çizgisi paper-white. Dark modda AI sayacı `aiLine` `#8F9BFF` olsun.

## 10. Ayarlar — M (yedek/iCloud L) · orta risk
**Sorun (12, 12b):** 834 pt ekranda 660 pt'lik tek sütun var, beş bölüm alt alta kaydırılıyor. “AI” başlığı düz metin, diğer başlıklar mono eyebrow. Panel/Card segmentinin etiketi yok. Kart yarıçapı ~22 pt (spec: 14). Depolama bölümünde sadece üç sayı var: yedek, iCloud, “tümünü dışa aktar” ve çöp kutusu yok. Kullanıcı veri kaybı riskini göremiyor.

**Öneri (06):**
- İki sütun: solda kategoriler, sağda detay (iPadOS Ayarlar düzeni). Kategoriler: Genel · Kalem / Pencil & Ink · AI Tutor (kobalt ikon) · Kütüphane / Library · Depolama / Storage & Backup · Hakkında / Help & About. Split View'da tek sütuna insin.
- Sol sütunun altında günlük AI kotası küçük bir ölçer olarak dursun.
- **Storage & Backup:** dağılım çubuğu (PDFs / Ink / AI answers / Thumbnails), iCloud sync + durum, Files'a otomatik yedek + son yedek zamanı, “Şimdi yedekle…”, “Tümünü PDF olarak dışa aktar…”, Recently Deleted, küçük resim önbelleğini temizle.
- **Library:** önizleme modu, varsayılan kağıt, varsayılan sıralama, “son sayfada aç”.
- Bütün başlıklar mono eyebrow, kartlar 14 pt, satır ikonları kaldırılsın.

**Risk:** iCloud senkronu ayrı bir mühendislik işi (çakışma çözümü, PencilKit verisi). İlk adımda Files'a `.flowpen` arşiviyle yedek ve “tümünü dışa aktar” yapılabilir.

## 11. Dar genişlik / Split View — S–M · düşük risk
**Öneri (05, sağda, 507 pt):** Compact genişlikte sidebar tamamen overlay olsun. Başlık Fraunces 34, “New” butonu kısalsın. Arama alanı “Search” olsun, konu sekmeleri yatay kaydırılsın. Continue tek kart, ızgara 3 sütun (~149 pt) ve meta satırında konu gizli (sırt rengi yeterli). Araç çubuğunda seç ikonu ve Ayarlar kalsın. Slide Over (~375 pt) için liste görünümü otomatik önerilsin.

## 12. İlk açılış, boş durumlar, açılış geçişi — S–M · düşük risk
**Öneri (mockup yok):**
- **İlk açılış:** Mevcut 3 kartlık tur (Write · Ask · Language) kalsın ama son adım “Örnek defteri aç / Open the sample” ve “PDF içe aktar / Import a PDF” olsun. Örnek defter “Unfiled”a düşsün ve bir kez silinince geri gelmesin.
- **Boş kütüphane:** Belgedeki üç kapaklı illüstrasyon korunsun. Altına iki hızlı başlangıç eklensin: “Boş defter (Çizgili)” ve “PDF içe aktar”, ayrıca “ya da buraya bir PDF sürükle”. Boş konu: “Bu konuda defter yok · Bir defteri buraya sürükle / New in Chemistry”.
- **Arama sonuçsuz:** “‘entropi’ için sonuç yok · Tüm konularda ara” bağlantısı.
- **Açılış → kütüphane:** Launch ekranı kağıt zemin + wordmark. Kütüphaneye geçişte içerik 0.18 sn fade ile gelsin, kartlar aşamalı (stagger) animasyon almasın. Defter açılışı belgedeki zoom geçişiyle olsun (iOS 18 `.navigationTransition(.zoom)`). Uygulama son açık defterde kapandıysa doğrudan o defter açılsın (ayarlanabilir).

---

### Arama hakkında not (öneri 1'in uzantısı)
Arama sonuçları bölümlere ayrılsın: **Defterler** (isim), **Sayfalar** (PDF metni; bulunan satırın küçük resmi ve eşleşme vurgusu), **El yazısı** (Vision ile tanınan mürekkep, sonraki adım) ve **AI cevapları** (kobalt nib). Sonuca dokununca defter ilgili sayfada açılsın. Efor: PDF metni için M, el yazısı için L.

### Doğrulama
Mockup'lar HTML/CSS ile hazırlanıp Playwright'ta 2x render edildi (Inter + bundled Fraunces + Lucide ikonları; SF Mono yerine DejaVu Sans Mono). “Önce” görselleri `docs/screens` içindeki gerçek ekran görüntüleri. Uygulama kodu değiştirilmedi, uygulama çalıştırılmadı.
