# Ulak V1 — iOS HTTP istemcisi

30 Aralık 2026 · Tasarım onaylandı · [Geliştirme planı](../plans/2026-12-30-ulak-v1.md)

## Amaç ve kapsam

Modüler bir iOS uygulamasında geliştirici, bir endpoint'in beklediği yanıtı ve istek kurallarını aynı yerde görebilmeli. Feature modülleri token yenileme, ağ erişimi ve hata ayrıştırma kodunu tekrarlamadan aynı istemciyi kullanabilmeli. Uygulama, bağlantı yokluğunu hem bir isteğin sonucu olarak hem de ekran açıkken izleyebilmeli.

Hedef iOS 16.4+, Swift 6.4 araçları, Swift 6 dil modu ve tam concurrency denetimi. Tasarım sırasında kullanılan derleyici Swift 6.4.4. Yereldeki Swift 6.0 paket denemesi V1 sözleşmesini belirlemiyor. Aşağıdaki imzalar kullanım taslaklarıdır. **Öneri** olarak belirtilen ayrıntılar onaylanan tasarıma dahildir.

## Yaklaşım ve paket sınırları

| Karar | Değerlendirilen yaklaşımlar ve seçim gerekçesi |
| --- | --- |
| Paket yapısı | Üç ürün daha az modül gerektiriyordu. Dört ürün seçildi. Feature'lar yalnızca ortak sözleşmelere bağımlı kalabiliyor. |
| Endpoint | Her isteğe ayrı protokol uyarlaması yerine generic değer ve zincirlenebilir metotlar seçildi. Statik fonksiyonlar ilgili çağrıları grupluyor. |
| Yaşam döngüsü | Her feature'ın kendi istemcisini kurması oturum koordinasyonunu zorlaştırıyor. App tek istemciyi FactoryKit ile paylaşıyor. Global `Ulak.shared` ve ek transport soyutlaması yok. |
| Güvenlik | Tam sertifika eşleştirmesi seçildi. Anahtar pinleme kapsam dışında. Yenileme öncesi sonraki sertifika uygulamayla dağıtılmalı. |
| Dosyalar | Foreground aktarım seçildi. Arka plan oturumları ve uygulama yeniden başlatıldığında aktarımı geri yükleme V1 dışında. |

Tek Swift Package dört ürün sunar. **Öneri.** Apple framework'leri dışında zorunlu bağımlılık eklemeyelim.

| Ürün | İçerik | Paket içi bağımlılık |
| --- | --- | --- |
| `UlakCore` | `HTTPClient`, endpoint ve servis tipleri, hata ve ilerleme modelleri, gözlemci sözleşmeleri | Yok |
| `Ulak` | URLSession, kimlik doğrulama, retry, cache, bağlantı takibi, sertifika denetimi, dosya aktarımı | UlakCore |
| `UlakLogging` | İsteğe bağlı log gözlemcisi | UlakCore |
| `UlakTesting` | Test ve Preview için sahte istemci | UlakCore |

**Öneri.** `Ulak` bir `final class` ve `Sendable` olsun. Ayarları değişmez tutalım. Paylaşılan değişken durumu ilgili actor yönetsin. App, açılışta yapılandırmayı doğrulayıp tek istemciyi FactoryKit'e kaydeder. Ortak DI modülü `any HTTPClient` kaydını yayınlar. Repository'ler bu değeri initializer ile alabilir. FactoryKit uygulamada kalır. App oturum kapatırken eski kullanıcıya ait bekleyen işleri ve kimlik bilgilerini geçersiz kılar.

## Endpoint ve servisler

Öncelik endpoint, servis, istemci sırasındadır. Belirtilmeyen alan üst seviyeden gelir. Header adları büyük ve küçük harfe duyarsız birleştirilir. Auth, timeout, retry, connectivity, cache, encoder, decoder ve yanıt işleme kuralları bu hiyerarşiyi izler. Güvenlik kuralları host'a aittir ve endpoint ile gevşetilemez.

```swift
enum AccountAPI {
    static func orders(page: Int) -> Endpoint<[Order]> {
        .get("/orders")
        .service(.modern)
        .query(["page": page, "limit": 20])
        .headers(["Accept-Language": "tr"])
        .auth(.required)
    }
}

let orders = try await client.send(AccountAPI.orders(page: 1))
```

- Ortak gateway altındaki iki servis kendi path önekini ve yanıt kurallarını tanımlar. Örneğin `/v1` ile `/orders` birleşince `/v1/orders` olur. Servis seçimi opsiyoneldir. Ortak endpoint grubu aynı seçimi tekrarlamayı önler.
- Query tekil, toplu veya `Encodable & Sendable` model olabilir. Header tekil veya toplu verilir. Farklı tipte literal değerler için `Sendable` query değeri kullanılır. `nil` atlanır. Önerilen dizi biçimi aynı anahtarın tekrarıdır. İç içe modeller özel encoder gerektirir.
- JSON, form, ham veri ve multipart gövdeleri desteklenir. Boş yanıt bekleyen endpoint açıkça boş sonuç tipi kullanır. Kişisel header ve token yalnızca izin verilen hedefe iletilir. **Öneri.** V1'de host değiştiren ve HTTPS'ten HTTP'ye düşen yönlendirmeleri reddedelim.

## İstek, oturum ve yeniden deneme

1. İptali kontrol et, endpoint ayarlarını birleştir ve gövdeyi hazırla. Her gönderim için güncel kimlik bilgilerini al. İstek interceptor'ları sırasıyla çalışır. Hedef ve güvenlik kurallarını son istek üzerinden doğrula.
2. `.none` token eklemez. `.optional` mevcut geçerli token'ı kullanır. `.required` geçerli token almayı gerektirir. Uygulama token saklama ve logout işlemlerine sahiptir. Ulak hem storage + refresh endpoint hem de özel closure veya authenticator kabul eder.
3. Reactive strateji uygun 401 yanıtını, proactive süre eşiğini, hybrid ikisini de kullanır. Süre bilgisi olmayan hybrid istekler 401 yolunu kullanır. Refresh endpoint'i kendi refresh zincirini başlatamaz.
4. Aynı oturumdaki eş zamanlı istekler tek yenilemeyi paylaşır. Geç gelen 401 eski token'a aitse mevcut yeni token değerlendirilir. Çıkıştan sonra biten refresh yeni oturuma yazamaz. Kesin geçersiz refresh kimliği oturum bitişini bir kez bildirir. Bağlantı hatası logout başlatmaz.
5. **Öneri.** 401 sonrası en fazla bir tekrar yapılır. Yeniden üretilemeyen gövdeler veya yan etki riski olan işlemler açık izin ve güvenli tekrarlama sözleşmesi olmadan yeniden gönderilmez. Retry ve refresh bütçeleri birbirini sıfırlamaz.
6. Otomatik retry yalnızca GET, HEAD ve OPTIONS için en çok iki ek gönderim yapar. Geçici bağlantı kopması, timeout, 408, 429, 500, 502, 503 ve 504 adaydır. Üstel bekleme ve jitter uygulanır. Geçerli `Retry-After` süresinden erken denenmez. Sabit aralık, özel karar ve kapatma desteklenir. Diğer metotlar açık izin gerektirir. Sunucu destekliyorsa aynı işlem için aynı idempotency anahtarı korunur.

İstek ve yanıt interceptor'ları bir değeri değiştirebilir veya hata döndürebilir. Observer yalnızca olay alır. Her deneme aynı mantıksal istek kimliğini taşır. Logging varsayılan olarak kapalıdır. **Öneri.** Header, query ve gövde değerlerini loglara varsayılan olarak eklemeyelim. Yetkilendirme bilgilerini, çerezleri ve dosya içeriğini hiçbir log biçimine taşımayalım.

## Yanıt ve hata modeli

`async throws(UlakError)` çağrıları iptal, bağlantı, güvenlik, authentication, istek oluşturma, encoding, HTTP, iş kuralı, decoding ve diğer taşıma hatalarını ayırır. HTTP status, yanıt verisi ve alttaki hata uygun olduğunda çağırana sunulur. Bunlar otomatik loglanmaz. `isOffline`, `isCancelled`, `isTimeout` gibi yardımcılar ekran kodunu sade tutar.

Önce HTTP durumu ve olası 401/retry ele alınır. Son HTTP hatasında servis hata modeli denenir. Hata gövdesi çözülemese bile HTTP durumu korunur. 2xx yanıtında başarı modeli çözülmeden önce iş kuralı doğrulanır. Örneğin HTTP 200 ve `success: false` bir iş hatasıdır. Bu hata retry tetiklemez.

**Öneri.** Servis, kendi hata modelini ve başarı ölçütünü tanımlar. Endpoint bunları değiştirebilir. Uygulama `data.success`, doğrulama listeleri veya alan bazlı hatalar gibi biçimleri eşler. İç ve dış başarı göstergelerinin önceliğini bu eşleyici belirler. Tek `UlakError` tipi korunur. Uygulamaya ait hata tipi gerektiğinde tip güvenli bir erişim metoduyla alınır. Varsayılan davranış standart JSON çözümlemesidir. Servis otomatik açma tanımlarsa `Endpoint<User>` iç modeli döndürür. Sayfalama bilgisi gereken çağrı tüm zarfı seçebilir.

## Bağlantı, iptal ve cache

- Varsayılan `.failFast`. İstemci veya endpoint bağlantı beklemeyi seçebilir. NWPathMonitor bir isteğin gönderilmesini engellemez. Gerçek bağlantı hatası `.connectivity(.noInternet)` olarak ViewModel'e ulaşır. Sunucunun erişilememesi ve timeout ayrı durumlardır.
- Tek monitor, her aboneye güncel durum ve değişiklikler için ayrı akış verir. Bir abonenin iptali diğerlerini etkilemez. **Öneri.** İlk ölçümden önce `.unknown` kullanalım. `waitsForConnectivity` session ayarı olduğu için iki politika da kullanıldığında aynı client altında ayrı, yeniden kullanılan session'lar açalım. Her ikisi de aynı güvenlik kurallarına uyar.
- Swift Task iptali etkin ağ işine iletilir. Bekleme, retry, ortak refresh bekleyişi ve decoding öncesinde iptal kontrol edilir. İptal edilen çağrı `.cancelled` döner. Diğer çağrıların beklediği refresh sürer.
- Native URLCache varsayılan olarak kapalıdır. Endpoint bazında etkinleştirme, bellek/disk kapasitesi ve temizleme sağlanır. Kapalı istek önceki cevabı okumaz ve yeni cevabı saklamaz. Sunucunun `no-store` kuralına uyulur. Özel TTL ve offline veri tabanı kapsam dışında. **Öneri.** İlk sürümde yalnızca kimlik bilgisi taşımayan, herkese açık GET isteklerinde HTTP cache açılabilsin. Servis kullanıcı değişiminde cache temizleyebilsin.

## Foreground upload ve download

V1 normal uygulama çalışması sırasında dosya yükleme, indirme, çoklu multipart alanları, ilerleme ve iptali destekler. Arka planda tamamlama garantisi, kalıcı aktarım kuyruğu ve pause/resume kapsam dışıdır.

**API önerisi.** Ayrı bir transfer nesnesi ve progress akışı yerine varsayılanı boş, isteğe bağlı `@Sendable` ilerleme closure'ı kullanalım. Sonuç ve iptal aynı Swift Task'a ait kalır. UI güncellemesi MainActor üzerinde yapılır.

```swift
let receipt = try await client.upload(DocumentAPI.submit(files)) { progress in
    // Gönderilen bayt ve biliniyorsa toplam boyut
}

let url = try await client.download(ReportAPI.statement, to: destination) { progress in
    // Alınan bayt ve biliniyorsa toplam boyut
}
```

- Upload normal yanıt doğrulamasından geçer. Multipart metin, Data ve dosya URL'lerini birlikte kabul eder. Boundary ve Content-Type otomatik hazırlanır. Büyük dosyalar RAM'e tümüyle alınmaz.
- İlerleme aktarılan baytı, biliniyorsa toplamı ve oranı taşır. Boyut bilinmiyorsa oran yoktur. Önerilen davranış her yeni denemede sayacı sıfırlayıp deneme numarasını bildirmektir. Tamamlanma ölçütü başarılı async dönüşüdür.
- **Öneri.** Download önce geçici dosyaya yazsın. HTTP ve servis doğrulamasından sonra hedefe taşısın. Var olan hedef korunur ve çakışma hata döner. İptal veya hata geçici dosyaları temizler. Kaynak dosya korunur. Büyük ikili dosyalar JSON olarak belleğe yüklenmez.

## TLS ve sertifika yenileme

Varsayılan sistem TLS güvenidir. Pin tanımlı host için standart güven zinciri, hostname ve süre doğrulamasından sonra sunucunun leaf sertifikasının DER verisi o host için tanımlı sertifikalardan biriyle eşleşmelidir. Özel bundle ve birden çok sertifika desteklenir. Tam host adı kullanılır. Başka host'un pinleri devralınmaz.

Boş pin listesi, eksik veya bozuk DER dosyası istemci kurulumunu durdurur. Eşleşme ve güven hatası isteği bitirir. Otomatik retry, normal session'a geri dönüş veya doğrulamayı kapatan seçenek yoktur. Aynı kurallar refresh ve dosya transferlerine de uygulanır. Rotasyonda geçerli ve sonraki sertifikalar sunucu değişiminden önce dağıtılır. Eski uygulama sürümleri sonraki pini içermiyorsa bağlantı kuramayabilir.

## İncelemede netleşen tasarım önerileri

- **Oturum sınırı.** V1'de bir istemci aynı anda tek kullanıcı oturumu ve tek token yenileme akışı yönetsin. Servisler farklı yanıt kuralları kullanabilir. Farklı kimlik alanlarına sahip bağımsız eş zamanlı oturumlar bu varsayımı değiştirir.
- **Hedef sınırı.** Kimlik bilgilerini yalnızca yetkilendirilen servisin HTTPS host'u, etkin portu ve normalize edilmiş path öneki içinde gönderelim. Path sınırı tam segment üzerinden kontrol edilsin. İstek interceptor'ından ve her yönlendirmeden sonra bu sınırı tekrar doğrulayalım. Yeni bir servise kimlik bilgisi göndermek için açık izin gereksin.
- **401 kararı.** Yalnızca token ile gönderilmiş, yeniden gönderilebilir, reactive veya hybrid stratejili çağrılardaki 401 yenileme başlatsın. Reactive modda mevcut token'ın geçerliliğini sunucu belirlesin. Tokensız optional çağrı, refresh çağrısı ve yeniden gönderilemeyen işlem 401'i doğrudan döndürsün. Uygulamanın refresh hata eşleyicisi yalnızca kesin geçersiz kimlik bilgisi durumunu oturum sonu olarak işaretlesin. Diğer yenileme hataları logout başlatmasın.
- **Yanıt sırası.** Ham HTTP durumu refresh ve retry kararlarını belirlesin. Observer her denemeyi görsün. Yanıt interceptor'ları yalnızca son yanıtta, servis doğrulamasından önce çalışsın. Gövdeyi dönüştürebilsinler, özgün HTTP durumunu değiştirmesinler.
- **İndirme doğrulaması.** Dosya endpoint'i beklenen içerik türlerini ve gerekirse geçici dosya URL'si ile HTTP metadata alan bir doğrulayıcıyı belirlesin. Örneğin PDF beklenirken gelen JSON, servis hata eşleyicisine yönlendirilsin. Tanınmayan içerik hata döndürsün. Beklenen dosya da JSON ise ayrımı endpoint doğrulayıcısı yapsın. Doğrulanmayan dosya hedefe taşınmasın.

## Kabul ölçütleri

Swift Testing ile ağdan bağımsız testler ve gerektiğinde kontrollü iOS entegrasyon testleri önerilir.

1. İki feature aynı client ile iki farklı servis kullanır. Aynı anda beş 401 tek refresh üretir. Bir çağrı iptal edildiğinde diğerleri devam eder.
2. HTTP 200 içindeki iş hatası, bozuk JSON ve HTTP 503 ayrı sonuçlar verir. Güvensiz tekrar ve iptal sonrası gönderim olmaz.
3. İki bağlantı abonesi bağımsız çalışır. Offline istek, bekleyen isteğin iptali ve bağlantının geri gelmesi doğrulanır.
4. Cache kapalıyken okuma/yazma olmaz. Açıkken geçerli cache, yeniden doğrulama ve `no-store` sınanır.
5. Geçerli ve sonraki DER ayrı ayrı kabul edilir. Yanlış host, geçersiz zincir ve pin uyuşmazlığı engellenir.
6. Çok dosyalı yükleme, belirsiz boyutlu indirme, iptal, hedef çakışması ve geçici dosya temizliği sınanır. HTTP 200 ile gelen JSON hatası PDF olarak kaydedilmez.

Özel tip adları, dosya organizasyonu, test fixture'ları ve dahili koordinasyon ayrıntıları geliştirme planında ele alınmıştır.
