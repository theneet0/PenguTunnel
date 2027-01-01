# PenguTunnel v11.0.3

**Linux x86_64 · Installer v11.0.3** · [Release ZIP](https://github.com/theneet0/PenguTunnel/releases/download/v11.0.3/PenguTunnel-11.0.3-linux-amd64.zip) · [SHA256SUMS](SHA256SUMS) · [English](#english-quick-start)

<div dir="rtl">

## نصب و اجرای منو

روی هر دو سرور لینوکسی با معماری `x86_64` و `systemd`، با دسترسی روت یکی از دستورهای زیر را اجرا کنید. برای نصب از فایل، بخش نصب دستی را ببینید.

**گیت‌هاب مستقیم**

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/theneet0/PenguTunnel/main/run.sh)
```

**میرور jsDelivr**

```bash
bash <(curl -fsSL https://cdn.jsdelivr.net/gh/theneet0/PenguTunnel@v11.0.3/run-cdn.sh)
```

**میرور GhProxy برای ایران**

```bash
bash <(curl -fsSL https://gh-proxy.com/https://raw.githubusercontent.com/theneet0/PenguTunnel/v11.0.3/run-iran.sh)
```

اسکریپت‌های راه‌انداز هش هسته و منو را قبل از جایگزینی بررسی می‌کنند. برای باز کردن دوبارهٔ منو دستور `pengu` یا `pengutunnel` را بزنید. دستورات بالا با `curl | bash` هم قابل اجرا هستند.

## تنظیم کلید مشترک

برای ساخت کانفیگ جدید در هر دو حالت TUN و L4، در سمت اول در مرحلهٔ کلید مشترک Enter بزنید تا منو یک کلید تصادفی 32 بایتی بسازد. همان کلید نمایش‌داده‌شده را در سمت دوم وارد کنید. اگر در هر دو سمت Enter بزنید، دو کلید متفاوت ساخته می‌شود و اتصال برقرار نمی‌شود.

ارتقا کلیدهای قبلی را تغییر نمی‌دهد. اگر قبلاً از کلید عمومی استفاده کرده‌اید، آن را در هر دو سمت با یک کلید محرمانهٔ یکسان جایگزین کنید. فیلد لایسنس جداست.

## ارتقا

برای نصب یا ارتقا روی هر دو سرور، یکی از دستورهای بالا را اجرا کنید. راه‌انداز پیش از جایگزینی هسته از نسخهٔ متفاوت قبلی پشتیبان می‌گیرد. برای راه‌اندازی دوبارهٔ سرویس‌های تونل پس از ارتقا، گزینهٔ 2 منو را باز کنید. وضعیت اتصال را با گزینهٔ 3 بررسی کنید.

منوی نسخهٔ 11.0.3 هنگام اجرا به‌روزرسانی خودکار هسته را غیرفعال می‌کند. برای دریافت نسخه‌های بعدی، راه‌انداز را دوباره اجرا کنید.

## نصب دستی و بررسی فایل‌ها

بستهٔ ZIP را استخراج کنید و فایل‌های `pengutunnel` و `install.sh` را کنار هم نگه دارید.

```bash
cd PenguTunnel-11.0.3-linux-amd64
sha256sum -c SHA256SUMS
sudo bash install.sh
```

هنگام نصب دستی، اگر هسته تغییر کند، منو سرویس‌های تونل را دوباره راه‌اندازی می‌کند. ممکن است اتصال برای مدت کوتاهی قطع شود.

جزئیات بررسی بسته در [TESTS.json](TESTS.json) آمده است.

</div>

## English quick start

Run one of the commands above as root on both Linux amd64 hosts with systemd. The runner backs up a different installed core before replacing it. Reopen the menu with `pengu`. After upgrading, restart your tunnels in menu 2 and check their status in menu 3. Opening the menu disables automatic core updates.

For a new tunnel, press Enter at the PSK prompt on the first server and copy the generated key to the second server.

For a manual install, extract the release ZIP, run `sha256sum -c SHA256SUMS` in the extracted folder, then run `sudo bash install.sh`. Replacing a different core this way restarts tunnel services and may briefly interrupt traffic.

## SHA-256

| File | SHA-256 |
| --- | --- |
| `pengutunnel` | `bdbfead362e50622be7571871f4a9de56b9b852c1f54518c162ae753b1afaf2b` |
| `pengutunnel.gz` | `2f17bec25a424af54d221bb0a4094dba458624887cda4c7fb1690c61e3d54205` |
| `install.sh` | `e071cd99b9fe33734733f61183fa640cd5e8c174df30b3b3b050139b3a60d7b1` |
