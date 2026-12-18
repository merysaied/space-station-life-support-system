# Uyarı servisi (mail / SMS)

Uygulamadan bağımsız çalışan, kendi konteynerinde duran küçük bir Python servisidir.
MySQL node'larına doğrudan `monitor` hesabıyla bağlanır (bu hesapta `REPLICATION CLIENT` yetkisi var) ve şunlarda uyarı gönderir:

| Durum | Nasıl anlaşılır |
|---|---|
| Node düştü | MySQL bağlantısı kurulamaz |
| Replikasyon durdu | `Replica_IO_Running` veya `Replica_SQL_Running` = No |
| Replikasyon gecikmesi 2 sn'yi aştı | `Seconds_Behind_Source` > `ALERT_LAG_LIMIT` |

Sorun `ALERT_CONFIRM_CHECKS` (varsayılan 2) ardışık kontrolde görülürse mail gider. Sorun sürerse 10 dakikada bir hatırlatılır, düzelince "çözüldü" maili gider.

## Kurulum

1. `.env` ve `.env.example` dosyalarına şu satırları ekle:

```
# Uyarı servisi
ALERT_MAIL_TO=alici@example.com
ALERT_SMS_TO=
ALERT_INTERVAL=3
ALERT_LAG_LIMIT=2
ALERT_CONFIRM_CHECKS=2
ALERT_REPEAT_MINUTES=10
ALERT_DRY_RUN=1
SMTP_HOST=
SMTP_PORT=587
SMTP_STARTTLS=1
SMTP_USER=
SMTP_PASSWORD=
SMTP_FROM=
TWILIO_ACCOUNT_SID=
TWILIO_AUTH_TOKEN=
TWILIO_FROM=
```

2. Başlat (repo kökünden):

```
docker compose -f docker-compose.yml -f alert/docker-compose.alert.yml up -d --build alert
docker logs -f vtys-alert
```

`ALERT_DRY_RUN=1` iken mail/SMS gerçekten gitmez, log'a "MAIL (kuru çalıştırma)" satırı yazılır. Gerçek mail için `ALERT_DRY_RUN=0` yap ve SMTP bilgilerini doldur
(örnek Gmail: `SMTP_HOST=smtp.gmail.com`, port 587, `SMTP_USER` Gmail adresi, `SMTP_PASSWORD` **uygulama şifresi**). Gerçek şifreleri `.env.example`'a yazma, yalnızca `.env`'ye yaz.

SMS için Twilio hesabı gerekir (`TWILIO_*` ve `ALERT_SMS_TO=+90...`). Boş bırakılırsa SMS atlanır.

## Demo adımları

**1. Node düşmesi**

```
docker stop vtys-node2
```

Yaklaşık 6 saniye içinde log'da ve mailde `[VTYS UYARI] node2` görülür. Geri aç:

```
docker start vtys-node2
```

Birkaç saniye içinde `[VTYS ÇÖZÜLDÜ] node2` bildirimi gelir.

**2. Replikasyon gecikmesi (> 2 sn)**

Node 2'ye 15 sn yapay gecikme ver, Node 1'e bir yazma gönder:

```
docker exec -e MYSQL_PWD=Root_Pass_2026 vtys-node2 mysql -uroot -e "STOP REPLICA; CHANGE REPLICATION SOURCE TO SOURCE_DELAY=15; START REPLICA;"
docker exec -e MYSQL_PWD=Root_Pass_2026 vtys-node1 mysql -uroot -e "INSERT INTO formdb.AuditLogs (user_id, action, details) VALUES (NULL, 'ALERT_DEMO', 'gecikme testi');"
```

Gecikme 2 sn'yi geçince `[VTYS UYARI] node2: replikasyon gecikmesi ...` gelir. Normale döndür:

```
docker exec -e MYSQL_PWD=Root_Pass_2026 vtys-node2 mysql -uroot -e "STOP REPLICA; CHANGE REPLICATION SOURCE TO SOURCE_DELAY=0; START REPLICA;"
```

Gecikme eriyince çözüldü bildirimi gelir.

## Ayarlar

| Değişken | Varsayılan | Anlamı |
|---|---|---|
| `ALERT_INTERVAL` | 3 | kontrol aralığı (sn) |
| `ALERT_LAG_LIMIT` | 2 | gecikme eşiği (sn) |
| `ALERT_CONFIRM_CHECKS` | 2 | uyarıdan önce ardışık görülmesi gereken kontrol sayısı |
| `ALERT_REPEAT_MINUTES` | 10 | sorun sürerken hatırlatma aralığı |
| `ALERT_DRY_RUN` | 0 | 1 ise mail/SMS gönderilmez, log'a yazılır |
| `ALERT_NODE1_HOST` / `ALERT_NODE2_HOST` | node1 / node2 | izlenecek adresler |
