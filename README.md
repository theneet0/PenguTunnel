# PenguTunnel v9.0.6

**Linux x86_64 · Installer v10.0.7** · [Release ZIP](https://github.com/theneet0/PenguTunnel/releases/download/v9.0.6/PenguTunnel-9.0.6-linux-amd64.zip) · [SHA256SUMS](SHA256SUMS) · [English](#english-quick-start)

<div dir="rtl">

## نصب و اجرای منو

روی هر دو سرور لینوکسی با معماری `x86_64` و `systemd`، با دسترسی روت یکی از دستورهای زیر را اجرا کنید. برای نصب از فایل، بخش نصب دستی را ببینید.

**گیت‌هاب مستقیم**

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/theneet0/PenguTunnel/main/run.sh)
```

**میرور jsDelivr**

```bash
bash <(curl -fsSL https://cdn.jsdelivr.net/gh/theneet0/PenguTunnel@v9.0.6/run-cdn.sh)
```

**میرور GhProxy برای ایران**

```bash
bash <(curl -fsSL https://gh-proxy.com/https://raw.githubusercontent.com/theneet0/PenguTunnel/v9.0.6/run-iran.sh)
```

اسکریپت‌های راه‌انداز هش هسته و منو را قبل از جایگزینی بررسی می‌کنند. برای باز کردن دوبارهٔ منو دستور `pengu` یا `pengutunnel` را بزنید. دستورات بالا با `curl | bash` هم قابل اجرا هستند.

## تنظیم کلید مشترک

در ساخت کانفیگ جدید TUN یا L4، اگر در مرحلهٔ کلید مشترک Enter بزنید، منو این مقدار را در بخش `[security]` می‌نویسد.

```toml
psk = "free"
```

**کلید پیش‌فرض عمومی است.** برای استفادهٔ واقعی، یک کلید تصادفی و محرمانه انتخاب کنید و همان را در هر دو سمت وارد کنید. فیلد `[license].key` جداست. مقدار پیش‌فرض آن در منوی سرور خارج `pengucloud` است.

## ارتقا بدون تغییر کانفیگ‌های فعلی

روی هر دو سرور اجرا کنید. اجرای این دستور ممکن است هنگام راه‌اندازی مجدد سرویس‌ها اتصال را برای مدت کوتاهی قطع کند.

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/theneet0/PenguTunnel/main/run.sh) --repair-existing
```

برای میرورها هم می‌توانید `--repair-existing` را به انتهای دستور نصب اضافه کنید. اسکریپت قبل از جایگزینی هستهٔ متفاوت نسخهٔ پشتیبان می‌گیرد. کانفیگ‌ها و کلیدهای قبلی باقی می‌مانند. سرویس‌های مدیریت‌شدهٔ فعال یا ناموفق دوباره راه‌اندازی می‌شوند. سرویس‌هایی که عمداً متوقف شده‌اند متوقف می‌مانند. پس از ارتقا وضعیت هر دو سمت را در گزینهٔ 3 منو بررسی کنید.

## نصب دستی و بررسی فایل‌ها

بستهٔ ZIP را استخراج کنید. فایل‌های `pengutunnel` و `install.sh` باید کنار هم بمانند. برای دریافت وابستگی‌های سیستم ممکن است اینترنت لازم باشد.

```bash
cd PenguTunnel-9.0.6-linux-amd64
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
- گزینه‌های IL و XTP به هستهٔ `v10.0.4` یا بالاتر و FakeTCP به `v10.0.7` یا بالاتر نیاز دارند. منو در این نسخه جلوی انتخاب آن‌ها را می‌گیرد.
- جزئیات آزمون محلی این نسخه در [TESTS.json](TESTS.json) ثبت شده است. نتایج نسخهٔ قبلی در [تگ v6.2.1](https://github.com/theneet0/PenguTunnel/blob/v6.2.1/TESTS.json) موجود است.

</div>

## English quick start

Run the GitHub, jsDelivr or GhProxy command above as root on both Linux amd64 hosts with systemd. Reopen the menu with `pengu`. For an upgrade, append `--repair-existing` to the runner command. This keeps existing configurations and restarts managed active or failed services. Expect a brief interruption.

For new TUN and L4 configurations, Enter sets `psk = "free"`. This value is public. Use the same private random key on both peers for production. The license prompt is separate. Core v9.0.6 does not support the menu's FakeTCP, IL or XTP options.

For a local install, extract the release ZIP, run `sha256sum -c SHA256SUMS` and `bash install.sh --check` in the extracted folder, then run `sudo bash install.sh`. Use `sudo bash install.sh --repair-existing` to upgrade.

## SHA-256

| File | SHA-256 |
| --- | --- |
| `pengutunnel` | `0d9e537f5fc70cd02a3bf67d4429551630cb1271baae0229c3d14d1227ab032b` |
| `pengutunnel.gz` | `65d9ad6bf80266ab8e0732bc278f7ff648ee27d3b541f8688928edaf5de1012c` |
| `install.sh` | `15fcca7a69e6139f99fe43c72e7a66e5f0bea48e3526823595fca08589ef710c` |
