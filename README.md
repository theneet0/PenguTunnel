# PenguTunnel v10.0.7-r1

**Linux x86_64 · Installer v10.0.7** · [Release ZIP](https://github.com/theneet0/PenguTunnel/releases/download/v10.0.7-r1/PenguTunnel-10.0.7-r1-linux-amd64.zip) · [SHA256SUMS](SHA256SUMS) · [English](#english-quick-start)

<div dir="rtl">

## نصب و اجرای منو

روی هر دو سرور لینوکسی با معماری `x86_64` و `systemd`، با دسترسی روت یکی از دستورهای زیر را اجرا کنید. برای نصب از فایل، بخش نصب دستی را ببینید.

**گیت‌هاب مستقیم**

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/theneet0/PenguTunnel/main/run.sh)
```

**میرور jsDelivr**

```bash
bash <(curl -fsSL https://cdn.jsdelivr.net/gh/theneet0/PenguTunnel@v10.0.7-r1/run-cdn.sh)
```

**میرور GhProxy برای ایران**

```bash
bash <(curl -fsSL https://gh-proxy.com/https://raw.githubusercontent.com/theneet0/PenguTunnel/v10.0.7-r1/run-iran.sh)
```

اسکریپت‌های راه‌انداز هش هسته و منو را قبل از جایگزینی بررسی می‌کنند. برای باز کردن دوبارهٔ منو دستور `pengu` یا `pengutunnel` را بزنید. دستورات بالا با `curl | bash` هم قابل اجرا هستند.

## تنظیم کلید مشترک

برای ساخت کانفیگ جدید در هر دو حالت TUN و L4، در سمت اول در مرحلهٔ کلید مشترک Enter بزنید تا منو یک کلید تصادفی 32 بایتی بسازد. همان کلید نمایش‌داده‌شده را در سمت دوم وارد کنید. اگر در هر دو سمت Enter بزنید، دو کلید متفاوت ساخته می‌شود و اتصال برقرار نمی‌شود.

ارتقا کلیدهای قبلی را تغییر نمی‌دهد. اگر قبلاً از کلید عمومی استفاده کرده‌اید، آن را در هر دو سمت با یک کلید محرمانهٔ یکسان جایگزین کنید. فیلد لایسنس جداست.

## ارتقا بدون تغییر کانفیگ‌های فعلی

روی هر دو سرور اجرا کنید. اجرای این دستور ممکن است هنگام راه‌اندازی مجدد سرویس‌ها اتصال را برای مدت کوتاهی قطع کند.

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/theneet0/PenguTunnel/main/run.sh) --repair-existing
```

برای میرورها هم می‌توانید `--repair-existing` را به انتهای دستور نصب اضافه کنید. اسکریپت قبل از جایگزینی هستهٔ متفاوت نسخهٔ پشتیبان می‌گیرد. کانفیگ‌ها و کلیدهای قبلی باقی می‌مانند. سرویس‌های مدیریت‌شدهٔ فعال یا ناموفق دوباره راه‌اندازی می‌شوند. سرویس‌هایی که عمداً متوقف شده‌اند متوقف می‌مانند. پس از ارتقا وضعیت هر دو سمت را در گزینهٔ 3 منو بررسی کنید.

## نصب دستی و بررسی فایل‌ها

بستهٔ ZIP را استخراج کنید. فایل‌های `pengutunnel` و `install.sh` باید کنار هم بمانند. برای دریافت وابستگی‌های سیستم ممکن است اینترنت لازم باشد.

```bash
cd PenguTunnel-10.0.7-r1-linux-amd64
sha256sum -c SHA256SUMS
bash install.sh --check
sudo bash install.sh
```

برای ارتقای نصب قبلی از داخل همین پوشه، دستور آخر را با `sudo bash install.sh --repair-existing` جایگزین کنید.

برای بررسی دسترسی TCP به مقصد، آدرس و پورت واقعی را جایگزین کنید.

```bash
bash install.sh --diagnose-target 10.20.0.2 111
```

## سازگاری و آزمون‌ها

- این بسته هسته و منو را روی نسخه‌های بالا نگه می‌دارد. برای ارتقا از راه‌انداز مخزن یا ZIP انتشار بعدی استفاده کنید. به‌روزرسانی خودکار هسته از سرورهای دیگر غیرفعال است.
- گزینه‌های IL و XTP به هستهٔ `v10.0.4` یا بالاتر و FakeTCP به `v10.0.7` یا بالاتر نیاز دارند. این نسخه شرط هر سه را دارد. در FakeTCP کلید باید حداقل 16 کاراکتر باشد و با زدن Enter کلید تصادفی ساخته می‌شود.
- جزئیات آزمون محلی این نسخه در [TESTS.json](TESTS.json) ثبت شده است. نتایج نسخهٔ قبلی در [تگ v9.0.6](https://github.com/theneet0/PenguTunnel/blob/v9.0.6/TESTS.json) موجود است.

</div>

## English quick start

Run the GitHub, jsDelivr or GhProxy command above as root on both Linux amd64 hosts with systemd. Reopen the menu with `pengu`. For an upgrade, append `--repair-existing` to the runner command. This keeps existing configurations and restarts managed active or failed services. Expect a brief interruption.

For TUN and L4, press Enter at the PSK prompt on one peer to generate a random 32-byte key. Copy that key to the second peer. Pressing Enter independently on both peers generates mismatched keys. Upgrades preserve existing keys. Replace any previously shared public key on both peers. The license prompt is separate. The core now meets the version requirements for FakeTCP, IL and XTP. FakeTCP requires at least 16 characters and generates a key on Enter.

For a local install, extract the release ZIP, run `sha256sum -c SHA256SUMS` and `bash install.sh --check` in the extracted folder, then run `sudo bash install.sh`. Use `sudo bash install.sh --repair-existing` to upgrade.

## SHA-256

| File | SHA-256 |
| --- | --- |
| `pengutunnel` | `edd265f3508ca691765b171d748416cc032797b217fc4babdcb18d53de32bf27` |
| `pengutunnel.gz` | `bf5ab63f2f4b1b13360ff1b65ddf0b7d99ca68dded73cce0adb4dd8e469d090a` |
| `install.sh` | `3076a37b5bcc16ab12aac3b36021abf0dfe209803b33fc1b015dfdb5e96e47cf` |
