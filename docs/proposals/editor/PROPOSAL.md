# FlowPen — Editör ve Mürekkep Araçları: Tasarım Önerileri

**Kapsam:** Üst bar / araç çubuğu, araç seçenek panelleri, sayfa göstergesi ve gezinme, küçük resim ve arama panelleri, çözüm alanı, kement seçimi, geri al/yinele, zoom/sığdır, yatay düzen, karanlık modda sayfa, boş sayfa ve şablonlar, mikro hareketler.
**Dayanak:** `docs/DESIGN.md` (Study Paper v2) ve `docs/screens/2*.png`, `32-lasso-move.png`, `34-heavy-ink.png` gerçek ekran görüntüleri.
**Durum:** Yalnızca öneri. Uygulama kodunda hiçbir değişiklik yapılmadı.

Görseller (iPad 11", 834 × 1194 portrait / 1194 × 834 landscape, @2x):

| Dosya | İçerik |
|---|---|
| `01-top-bar.png` | Tek parça üst bar, kalem ön ayarları, sayfa sürgüsü, sayfa göstergesi durumları |
| `02-tool-options.png` | Kalem / vurgulayıcı / silgi / kement panelleri, Pencil hover silgi halkası |
| `03-lasso.png` | Kement seçimi + eylem şeridi + "AI'a sor", renk değiştirme, "daha fazla" menüsü, taşıma kılavuzu |
| `04-panels.png` | İterek açılan "Sayfalar" paneli ve gruplu "Ara" paneli, sayfada adım adım gezinme |
| `05-space-templates.png` | Satıra yapışan çözüm alanı, uzun basma menüsü, sayfalar arası "+" ve şablon seçici |
| `06-landscape-dark.png` | Yatay + karanlık: küçük resim şeridi, yan kağıt, sıcak loş kağıt tonu, "⋯" görünüm menüsü |

Mockup kaynakları (HTML/CSS + Playwright): `/tmp/prop-editor/src/*.html`, oluşturucu `/tmp/prop-editor/render.js`.

---

## Ekran görüntülerinde gördüklerim (özet)

1. **Krom ile içerik çakışıyor.** Üst barın zemini yok: başlık "Calculus Sample", araç kapsülü ve sağdaki ikon grubu sayfanın üstünde süzülüyor. Sayfa kaydırıldığında metin başlığın ve durum çubuğunun altına giriyor (`24-jump`, `34-heavy-ink`: PDF alt bilgisi "Calculus I – Lecture notes – 9" saatin yanında okunuyor). Bu, DESIGN.md §6'daki "52 pt katı bar + 1 pt alt çizgi" tanımıyla da çelişiyor.
2. **Kalem paneli "balon" gibi.** Kalın yuvarlatılmış bir balon ve geniş, bulanık bir gölge (`22-pen-options`). Önizleme yok. 6 renk + 3 kalınlık var, kalem tipi seçilemiyor.
3. **Kement işlevsiz.** Gri dolgulu bir kutu çiziyor, sayfa yakınlaşıyor, hiçbir eylem sunulmuyor (`32-lasso-move`).
4. **Paneller sayfayı örtüyor.** "Pages" paneli sayfayı soldan kesiyor ("chniques of integration") ve araç kapsülünün altına giriyor. Küçük resimlerde mürekkep, AI ya da yer imi izi yok (`25-thumbnails`). Arama sonuçları kelimenin ortasından başlıyor ve aynı sayfa üst üste tekrarlanıyor. Açılan klavye listenin yarısını kapatıyor (`26-search`).
5. **Çözüm alanı metni ikiye bölüyor.** "Department of Mathematics" satırı ortasından kesilmiş. Alanın sınırı, etiketi ya da tutamacı görünmüyor (`27-space`).
6. **Sayfa göstergesi çok silik.** Sağ alttaki "1 / 14" neredeyse görünmüyor ve zoom ya da sığdırma bilgisi vermiyor.
7. **Geri al ve yinele hep görünür ama çoğu zaman pasif.** Barda kalıcı yer kaplıyorlar ve jest karşılıkları yok.
8. Bütün ekran görüntülerinde sağ alt köşede kısa bir yay (kaydırma göstergesi ya da köşe çizimi olabilir) görünüyor. Kaynağı kontrol edilmeli.

---

## Öneriler (etkiye göre sıralı)

### 1. Tek parça, katı üst bar · Unified top bar — `01-top-bar.png`
- **Sorun:** Üç ayrı yüzer parça var (başlık, araç kapsülü, sağ ikonlar). İçerik bunların altından geçiyor, başlık ile PDF metni üst üste biniyor. Yer israf ediliyor, görünüm de dağınık.
- **Öneri:** Notability tarzında tek bir **56 pt** bar: `bg` zemin ve 1 pt `rule` alt çizgi. Solda geri oku ve başlık, başlığın altında mono "S. 4 / 14 · P. 4 / 14". Ortada araçlar kapsülsüz duruyor: aktif araç mürekkep kare, AI grubu `aiSoft` zemininde. Sağda Sayfalar / Ara / AI geçmişi / ⋯. Konu etiketi portrait'te başlık menüsüne taşınıyor, landscape'te geri geliyor. Sol/sağ dock seçilirse bugünkü dikey yüzer araç çubuğu kullanılmaya devam ediyor.
- **Neden:** Sayfa hiçbir zaman kromun altına girmez. Görsel gürültü azalır. GoodNotes ve Notability kullanıcısı aynı anda tek bir krom satırı görmeye alışkın. 52+12+44 pt'lik bugünkü yapıdan yaklaşık 40 pt dikey alan geri kazanılır.
- **Efor:** M · **Risk:** Orta. 834 pt genişlikte araçlar, ön ayarlar ve sağ ikonlar sığıyor ama başlık kısaltılmalı (title ≤ 120 pt, sonu "…"). Dock ayarı ile bar modu arasındaki geçiş test edilmeli.

### 2. Kement: eylem şeridi + "AI'a sor" · Lasso action bar — `03-lasso.png`
- **Sorun:** Seçimden sonra ne yapılabileceği belirsiz. Gri dolgu ve otomatik zoom kullanıcıyı bağlamdan koparıyor.
- **Öneri:** Seçimin hemen üstünde (yer yoksa altında) 46 pt'lik bir şerit açılıyor: **Kopyala / Copy · Kes / Cut · Çoğalt / Duplicate · Renk / Color · Sil / Delete · ⋯**, ayırıcıdan sonra tek kobalt düğme **AI'a sor / Ask AI**. Seçim çerçevesi mürekkep kesik çizgi `[3,3]` (DESIGN §AI-3), 4 köşe tutamacı ve mono boyut göstergesi var, dolgu %2.5, zoom yok. "Renk"e basılınca şerit yerinde renk paletine dönüşüyor. "⋯" menüsünde: Metne dönüştür / To text, Sayfaya taşı / Move to page, Öne-arkaya / Arrange, Sabitle / Lock, ayırıcının altında kobalt "Çözümümü kontrol et". Sürükleme sırasında kenar boşluğu ve satır kılavuzları görünüyor, seçim sayfa altına götürülünce sonraki sayfaya geçiyor.
- **Neden:** Rakiplerin hepsinde olan temel bir beklenti. Ayrıca normal kement de AI'ya köprü oluyor ve AI lassosunu hiç keşfetmemiş kullanıcı da AI'ya ulaşıyor. Kobalt yalnız AI eyleminde kalıyor.
- **Efor:** M (şerit, renk ve sil S; ölçek/döndürme ile sayfalar arası taşıma M) · **Risk:** PencilKit'in yerleşik kement menüsüyle çakışma. Kendi seçim katmanımız kullanılıyorsa `PKCanvasView` seçimini devre dışı bırakmak gerekebilir. "Metne dönüştür" için Vision'ın Türkçe el yazısı desteği doğrulanmalı.

### 3. Kenar panelleri iterek açılsın · Push-style side panels — `04-panels.png`
- **Sorun:** Panel sayfayı kesiyor. Küçük resimler bilgisiz, arama sonuçları dağınık.
- **Öneri:**
  - **Sayfalar / Pages:** 300 pt panel. Sayfa genişliği `min(kalan − 48, 900)` ile yeniden hesaplanıp ortalanıyor (`smooth`). Fraunces başlık "Sayfalar", sekmeler **Tümü / All · Yer imli / Bookmarked · AI**. 2 sütun A4 küçük resim; mürekkep ve vurgular küçük resme işleniyor, AI damgası kobalt kare, yer imi kurdelesi sol üstte. Uzun basıp sürükleyerek sıralama yapılabiliyor. Son hücre "Sayfa ekle / Add page".
  - **Ara / Search:** Sonuçlar sayfaya göre gruplanıyor (mini önizleme + bölüm başlığı + eşleşme sayısı). Snippet kelime sınırından "…" ile kesiliyor, tekrar yok. Filtreler: **Tümü · PDF metni · El yazısı · AI**. Sayfada bütün eşleşmeler sarı, geçerli eşleşme mürekkep çerçeveli. Alt ortada adımlayıcı **"5 / 17 ⌃ ⌄ ✕"**. Liste klavyenin üstünde bitiyor.
- **Neden:** "Örtme" kullanıcıya bir şeyin bozuk olduğu hissini veriyor. İtme modeli landscape'teki AI paneliyle de tutarlı (DESIGN §9b).
- **Efor:** M · **Risk:** PDFView ve PencilKit katmanlarının birlikte yeniden ölçeklenmesi (ink overlay koordinatları). Animasyon sırasında performans kontrol edilmeli. El yazısı araması için OCR indeksi ayrı bir iş (L) olarak sonraya bırakılabilir.

### 4. Araç seçenek panelleri · Tool option popovers — `02-tool-options.png`
- **Sorun:** Balon görünümlü, önizlemesiz ve sınırlı bir panel. Kementin hiç paneli yok.
- **Öneri:** Panel bara oklu bağlı, köşe 14, `surfaceRaised`, 1 pt `rule`, `high` gölge (bulanık hale yok).
  - **Kalem / Pen:** Canlı önizleme (seçili mürekkeple "f′(x) = 0"), 6 renk + "+" (özel renk panelin içinde açılıyor), **5 kalınlık**, mürekkep tipi **Dolma / Fountain · Tükenmez / Ballpoint · Kurşun / Pencil** (PencilKit `.fountainPen / .monoline / .pencil`), "Ön ayara kaydet / Save to presets".
  - **Vurgulayıcı / Highlighter:** 5 renk, 3 kalınlık, **Metne yapış / Snap to text lines** (PDF satır yüksekliğine oturur, metnin arkasında kalır), **Düz çizgi / Straight line**.
  - **Silgi / Eraser:** **Kısmi / Partial · Çizgi / Stroke · Vurgu / Highlight only**, 3 boyut, "Kalemine dön / Return to pen", basılı tutarak "Sayfayı temizle / Clear page".
  - **Kement / Lasso:** Filtre: El yazısı / Vurgular / Dikdörtgen seçim.
  - **Pencil hover:** Silgi halkası sayfada görünüyor, silinecek çizgiler %28'e soluyor (bugünkü pembe önizlemenin hover hali).
- **Neden:** Öğrencilerin en sık dokunduğu yüzey burası. "Yalnız vurgu sil" ve "metne yapışan vurgu" PDF üzerinde çalışırken en çok istenen iki küçük özellik.
- **Efor:** S–M · **Risk:** Düşük. Metne yapışma için PDFKit `PDFSelection` satır sınırları gerekiyor (M).

### 5. Kalem ön ayarları · Pen presets ("hokkalar") — `01-top-bar.png`, `02-tool-options.png`
- **Sorun:** Renk değiştirmek her seferinde paneli açmayı gerektiriyor (iki dokunuş ve bir göz kayması).
- **Öneri:** Kalem ya da vurgulayıcı aktifken barda 3 hokka beliriyor (son kullanılan ya da sabitlenmiş renk + kalınlık). Dokunmak geçiş yapıyor, uzun basmak düzenliyor. Vurgulayıcıda hokkalar yuvarlatılmış dikdörtgen.
- **Neden:** GoodNotes ve Notability'nin en çok kullanılan kısayolu. Ders çalışırken siyah, lacivert ve kırmızı arasında sürekli gidip gelinir.
- **Efor:** S · **Risk:** Düşük. Portrait'te yer bütçesi öneri 1 ile birlikte hesaplandı.

### 6. Çözüm alanı: satıra yapış, sınırı göster · Solution space — `05-space-templates.png`
- **Sorun:** Bölme metni ortadan kesiyor. Alanın sınırı ve boyutu görünmüyor.
- **Öneri:** Uzun basınca menü parmağın yanında açılıyor (ortada değil). Önce bir mürekkep kılavuz, alanın açılacağı **en yakın satır aralığını** gösteriyor. Alanın üst ve alt kenarında 1 pt kesik "kesim çizgisi" ve küçük makas işareti var, köşede "ÇÖZÜM ALANI · SOLUTION SPACE" etiketi. Alan seçiliyken sağ üstte zemin seçici (Boş / Noktalı / Kareli / Çizgili), altta "310 PT" yazan bir yükseklik tutamacı (24 pt ızgaraya yapışıyor). Mürekkep alanın dışına taşarsa alan kendiliğinden uzuyor.
- **Neden:** Metni bölmek "bozuk" görünüyor ve güveni düşürüyor. Görünür sınırlar alanın kalıcı ve düzenlenebilir olduğunu anlatıyor.
- **Efor:** M · **Risk:** PDFKit satır sınırlarının taranmış (görsel) PDF'lerde olmaması. Bu durumda yatay boşluk analizi (beyaz satır taraması) ya da serbest bölme yedeği gerekir.

### 7. Sayfa göstergesi → sürgü + zoom/sığdır · Page pill & scrubber — `01-top-bar.png`
- **Sorun:** "1 / 14" çok silik ve tek işlevli. Zoom seviyesi ve sığdırma kontrolü yok. 240 sayfalık bir kitapta hızlı gezinmenin yolu yok.
- **Öneri:** Gösterge boştayken %55 opaklıkta. Yakınlaştırılınca **"4 / 14 | %160 | ⤢ Sığdır / Fit"** gösteriyor, "Sığdır"a dokunmak genişliğe döndürüyor. Göstergeye dokunmak sayı alanı açıyor ("Git / Go", DESIGN §6). Kaydırırken sağ kenarda ince bir sürgü beliriyor: tutamaç sürüklenince yanında bir **önizleme balonu** çıkıyor (mini sayfa, "4 / 14", bölüm başlığı, "3 NOT · AI 1"). Her sayfa geçişinde `.selection` haptiği.
- **Neden:** Uzun PDF'lerde en büyük sürtünme gezinme. Safari ve Books'tan tanıdık bir kalıp.
- **Efor:** M · **Risk:** Sürgü ile kalemle yazma arasında jest çakışması. Sürgü yalnız kenardaki 24 pt'lik şeritte ve parmakla çalışmalı, Pencil'ı yok saymalı.

### 8. Sayfa şablonları ve sayfalar arası "+" · Page templates — `05-space-templates.png`
- **Sorun:** Boş sayfa yalnız "⋯" menüsünden ekleniyor, şablon yok.
- **Öneri:** İki sayfa arasındaki boşluğa dokunulduğunda "+" beliriyor. Popover aynı yerde açılıyor: "Sayfa 4'ten sonra / After p. 4" ve 6 şablon (**Boş / Blank, Çizgili / Lined, Kareli / Grid, Noktalı / Dotted, Cornell, Milimetrik / Graph**). Son seçilen şablon hatırlanıyor. Boş sayfa `solutionPaper` rengini ve PDF'in sayfa boyutunu (A4/Letter) alıyor. Aynı şablonlar çözüm alanında da kullanılıyor.
- **Neden:** Matematik ve fen öğrencisi için kareli ve milimetrik kağıt temel ihtiyaç. "Boş sayfa"nın değeri ancak şablonla tamamlanıyor.
- **Efor:** M · **Risk:** Şablonların dışa aktarımda PDF vektörü olarak basılması (export yolu) ayrıca ele alınmalı.

### 9. Geri al / yinele jestleri ve geri alma bildirimi · Undo affordances — (mockup yok)
- **Sorun:** Düğmeler barda sürekli duruyor ve çoğu zaman %30 opaklıkta. Silme ya da temizleme gibi büyük işlemlerden sonra güvence yok.
- **Öneri:** **İki parmakla dokun = geri al, üç parmakla dokun = yinele** (GoodNotes ve Notability standardı; ilk kullanımda bir kez ipucu). Geri al düğmesine uzun basınca küçük bir "geçmiş" kaydırıcısı açılıyor. Kement ile silme ya da sayfa temizleme sonrasında altta 4 saniyelik bir bildirim çıkıyor: **"Silindi · Geri al / Deleted · Undo"** (`StatusBanner` stili). Yinele düğmesi yalnız yinelenecek bir şey olduğunda barda görünüyor (`snappy` ile beliriyor).
- **Neden:** Kalem kullanıcısı elini kaldırıp bara gitmek istemiyor. Bildirim yıkıcı işlemleri güvenli kılıyor.
- **Efor:** S · **Risk:** İki parmakla dokunmanın, iki parmakla zoom ve kaydırma ile karışmaması için kısa süre ve hareket eşiği gerekli.

### 10. Yatay düzen: küçük resim şeridi + yan kağıt · Landscape — `06-landscape-dark.png`
- **Sorun:** Yatayda sayfanın iki yanında geniş ve kullanılmayan bir alan kalıyor (bkz. `28-dock-left`).
- **Öneri:** İsteğe bağlı, 84 pt'lik kalıcı **küçük resim şeridi** (sol). Sayfanın sağına yapışan, noktalı, yazılabilir 280 pt'lik **Yan kağıt / Side paper**: PDF'e dokunmadan sorunun hemen yanında çözüm yapılabiliyor, sayfayla birlikte kayıyor, dışa aktarımda sayfanın yanına ekleniyor. Bar yatayda konu etiketini geri alıyor. Görünüm ayarları "⋯" popover'ında tek yerde: Kağıt tonu, **Sığdır: Genişlik / Sayfa**, Küçük resim şeridi, Yan kağıt.
- **Neden:** "Soru solda, çözüm sağda" ders çalışmanın doğal düzeni. Notability'nin sayfa dışı alanına benzer ama daha düzenli.
- **Efor:** Şerit M, yan kağıt L · **Risk:** Yan kağıt veri modeline yeni bir kavram ekliyor (sayfa başına ek ink canvas) ve export düzeni de değişiyor. Önce yalnız şerit ve sığdırma ile başlanabilir.

### 11. Karanlık modda sıcak loş kağıt · Dark page tone — `06-landscape-dark.png`
- **Sorun:** Mevcut spec'teki %16 siyah örtü sayfayı soğuk griye çeviriyor, kırmızı ve turuncu mürekkep çamurlaşıyor.
- **Öneri:** Örtü yerine **çarpma tonlu kağıt**: varsayılan "Sıcak loş" `#DDD5C4`, ayrıca "Orijinal" ve "Gece" `#B9B2A4`. Sayfa kenarı 1 pt siyah, gölge yok. Mürekkep yazıldığı gibi kalıyor. Sayfa üzerindeki AI işaretleri açık-mod kobaltını koruyor (DESIGN §1 notu). Karanlık modda aktif araç Stone `#8A8478`.
- **Neden:** Kağıt hissi korunuyor ve gece çalışırken göz yormuyor. Değişiklik tek satırlık bir render ayarı.
- **Efor:** S · **Risk:** Düşük. Metin kontrastı hâlâ yaklaşık 13:1. Taranmış PDF'lerde ton çarpması kontrol edilmeli.

### 12. Küçük, sakin hareketler · Delightful motion — (mockup yok)
- **Mürekkep damlası:** Ön ayar ya da renk değişince araç ikonunun altındaki 5 pt'lik nokta 120 ms'de "dolarak" yeni renge geçiyor (`snappy`).
- **Kement kapanışı:** Seçim çizgisi parmağın kalktığı yerden kapanıyor ve dash'ler bir kez yürüyüp duruyor (Reduce Motion açıkken statik).
- **Silme:** Çizgi silgisiyle silinen çizgi 150 ms'de %0'a sönerken 1 pt kadar küçülüyor (patlama ya da parçacık efekti yok).
- **Çözüm alanı açılışı:** Alttaki içerik `smooth` ile kayıyor ve noktalı ızgara yukarıdan aşağı 200 ms'de beliriyor.
- **Panel itmesi:** Sayfa küçülürken mürekkep katmanı aynı karede ölçekleniyor (titreme yok). Haptik: panel yerine oturunca `.selection`.
- **Efor:** S · **Risk:** Düşük. Hepsi DESIGN §4'teki mevcut token'larla yapılabiliyor ve Reduce Motion kurallarına uyuyor.

---

## Önerilen uygulama sırası
1. **Hızlı kazanımlar (S):** 11 karanlık ton, 5 ön ayarlar, 9 jestler ve bildirim, 4 panel görsel düzeltmesi (gölge, önizleme, silgi modları).
2. **Temel düzen (M):** 1 tek parça bar, 3 iterek açılan paneller ve gruplu arama, 7 gösterge ve sürgü.
3. **Özellik (M–L):** 2 kement eylem şeridi, 6 çözüm alanının satıra yapışması, 8 şablonlar, 10 şerit (yan kağıt en son).

## Varsayımlar ve açık sorular
- Portrait 834 pt genişlikte tek satır barın sığdığı mockup'ta gösterildi. 13" iPad ve Split View (1/2 genişlik) için barın ikinci satıra ya da "⋯" menüsüne taşma kuralı tanımlanmalı.
- "Metne dönüştür" ve "El yazısında ara" için Vision'ın Türkçe el yazısı doğruluğu henüz doğrulanmadı.
- Yan kağıt ve şablonların PDF dışa aktarımına nasıl gireceği ürün kararı gerektiriyor.
- Mockup'larda mürekkep, Caveat yazı tipiyle glif başına rastgele kaydırılarak taklit edildi. Gerçek PencilKit çizgisi daha ince ve basınca duyarlı görünecek.
