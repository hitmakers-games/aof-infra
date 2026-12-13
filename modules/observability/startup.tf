# AOF-3647. Indexed stream filters distinguish production from staging before
# parsing the event. The Hetzner dev stream also carries tstDev and tstFea.
locals {
  startup_filter = trimspace(<<-LOGQL
    {service_name=~"aof-back|tomcat",namespace=~"(aof-release)?",env=~"$${environment:raw}"} |= "startup_v1 country="
    | label_format site=`{{ if eq .namespace "aof-release" }}RU{{ else if eq .env "prod" }}RU{{ else if or (eq .env "prod-en") (contains "[tstEn]" __line__) }}EN{{ else }}SKIP{{ end }}`
    | site=~"RU|EN"
    | regexp `startup_v1 (?P<fields>country=[A-Z]{2} geo=[A-Za-z0-9_= ]+)`
    | line_format "{{.fields}}" | logfmt | __error__=""
    | label_format site=`{{ if or (eq .world "RU") (eq .world "EN") (eq .world "OTHER") }}{{.world}}{{ else }}{{.site}}{{ end }}`
    | site=~"$${world:regex}" | platform=~"$${platform:regex}" | country=~"$${country:regex}" | geo=~"$${geo:regex}"
    | version=~"$${version:raw}" | start=~"$${scenario:raw}"
  LOGQL
  )
  startup_clock   = "$${clock:raw}"
  startup_visible = "${local.startup_filter} | hidden=\"0\" | result=\"ok\" | ${local.startup_clock}=~\"[0-9]+\""
  startup_ok      = "${local.startup_visible} | stage=\"$stage\""
  startup_count   = "sum(count_over_time(${local.startup_ok} | keep stage [$__range]))"
  startup_variables = [
    { name = "world", label = "Мир", values = ["RU", "EN", "OTHER"] },
    { name = "platform", label = "Платформа", values = ["WEB", "ANDROID", "IOS", "RUSTORE", "UNKNOWN"] },
    { name = "country", label = "Страна", values = split(" ", "RU US CA GB AU NZ DE AT FR ES KR HK TW MO VN TH BR MX CL UY PA CR PR ZZ") },
    { name = "geo", label = "Источник страны", values = ["edge", "store", "unknown"] }
  ]
  startup_stage_names = {
    hero     = "Выбор героя", battle = "Первый бой", road = "Дорога после боя", direct = "Сразу дорога",
    prologue = "Пролог", resume_road = "Возврат на дорогу", resume_battle = "Возврат в бой"
  }
  startup_panels = concat(
    [
      { title = "Замеры", unit = "short", queries = { "Успешные переходы" = local.startup_count } },
      { title = "Медиана", unit = "ms", queries = { "p50" = "quantile_over_time(0.5, ${local.startup_ok} | keep ${local.startup_clock} | unwrap ${local.startup_clock} | __error__=\"\" [$__range]) by ()" } },
      { title = "p95 · ≥20", unit = "ms", queries = { "p95" = "quantile_over_time(0.95, ${local.startup_ok} | keep ${local.startup_clock} | unwrap ${local.startup_clock} | __error__=\"\" [$__range]) by () and (${local.startup_count} >= 20)" } },
    ],
    [for seconds in [5, 10, 30] : {
      title   = "Дольше ${seconds} с", unit = "percent"
      queries = { "Доля" = "100 * avg_over_time(${local.startup_ok} | label_format slow=`{{ if gt (int .${local.startup_clock}) ${seconds * 1000} }}1{{ else }}0{{ end }}` | keep slow | unwrap slow | __error__=\"\" [$__range]) by ()" }
    }]
  )
  startup_bars = [
    { title = "Медиана по этапам", unit = "ms", q = [
      { name = "{{stage}}", expr = "quantile_over_time(0.50, ${local.startup_visible} | keep stage,${local.startup_clock} | unwrap ${local.startup_clock} | __error__=\"\" [$__range]) by (stage)" }
    ] },
    { title = "Завершено по платформам · выбранный этап", unit = "short", q = [
      { name = "{{platform}}", expr = "sum by (platform) (count_over_time(${local.startup_ok} | keep platform [$__range]))" }
    ] },
    { title = "Медиана по странам · выбранный этап", unit = "ms", q = [
      { name = "{{country}} · {{geo}}", expr = "quantile_over_time(0.50, ${local.startup_ok} | keep country,geo,${local.startup_clock} | unwrap ${local.startup_clock} | __error__=\"\" [$__range]) by (country,geo)" }
    ] },
    { title = "Завершено по странам · выбранный этап", unit = "short", q = [
      { name = "{{country}} · {{geo}}", expr = "sum by (country,geo) (count_over_time(${local.startup_ok} | keep country,geo [$__range]))" }
    ] },
    { title = "Сбои, выходы и задержки · все этапы", unit = "short", q = [
      { name = "{{stage}} · {{result}}", expr = "sum by (stage,result) (count_over_time(${local.startup_filter} | result=~\"stall|error|exit\" | keep stage,result [$__range]))" },
      { name = "{{stage}} · сбой с восстановлением", expr = "sum by (stage) (count_over_time(${local.startup_visible} | errors > 0 | __error__=\"\" | keep stage [$__range]))" }
    ] },
    { title = "Медиана времени по платформам · выбранный этап", unit = "ms", q = [
      { name = "{{platform}}", expr = "quantile_over_time(0.5, ${local.startup_ok} | keep platform,${local.startup_clock} | unwrap ${local.startup_clock} | __error__=\"\" [$__range]) by (platform)" }
    ] }
  ]
  startup_details = [
    { title = "API · медиана на выбранном этапе", unit = "ms", metrics = { profile = "Профиль", register = "Регистрация", status = "Статус боя", complete = "Завершение боя", places = "Места на дороге", lang = "Язык" } },
    { title = "Клиент · медиана на выбранном этапе", unit = "ms", metrics = { module = "Готовность модуля", blocked = "Остаток ожидания", ready = "Дорога видна", js = "Передача модуля с ожиданием", jswait = "Первый байт JS" } },
    { title = "Сеть · медиана первого документа", unit = "ms", metrics = { nav = "До запроса", dns = "DNS", tcp = "TCP", tls = "TLS", connect = "Соединение целиком", ttfb = "Первый байт HTML", html = "Передача HTML" } },
    { title = "Оболочки · медиана от запуска", unit = "ms", metrics = { native = "До открытия WebView", route = "Из них выбор мира", launch = "До готовности с учётом оболочки" } },
    { title = "Трафик · медиана", unit = "decbytes", metrics = { bytes = "Файлы игры", jsbytes = "JS игрового модуля" } },
    { title = "Покрытие замерами · число событий", unit = "short", metrics = { nav = "Навигация", dns = "DNS", tcp = "TCP", tls = "TLS", native = "Оболочка", route = "Выбор мира" } }
  ]
  startup_all_bars = concat(local.startup_bars, [for item in local.startup_details : {
    title = item.title, unit = item.unit
    q = [for metric, title in item.metrics : {
      name = title
      expr = item.unit == "short" ? "sum(count_over_time(${local.startup_ok} | ${metric}=~\"[0-9]+\" | keep stage [$__range]))" : "quantile_over_time(0.5, ${local.startup_ok} | ${metric}=~\"[0-9]+\" | keep ${metric} | unwrap ${metric} | __error__=\"\" [$__range]) by ()"
    }]
  }])
}

locals {
  startup_dashboard = {
    uid           = "aof-startup"
    title         = "Mirrorland · Загрузка игры"
    description   = "Время входа и первых переходов. Время веб-части отсчитывается от навигации. Полный запуск включает оболочку. События без выбранного замера исключены."
    schemaVersion = 39
    version       = 1
    tags          = ["aof", "startup", "AOF-3647"]
    editable      = false
    timezone      = "browser"
    time          = { from = "now-2h", to = "now" }
    refresh       = ""
    templating = { list = concat(
      [
        { type = "custom", name = "environment", label = "Контур", query = "Стенды : (dev)?, Прод : prod(-en)?", current = { text = "Стенды", value = "(dev)?" } },
        { type = "custom", name = "stage", label = "Этап", query = join(", ", [for value, label in local.startup_stage_names : "${label} : ${value}"]), current = { text = "Выбор героя", value = "hero" } },
        { type = "custom", name = "clock", label = "Отсчёт", query = "Веб-часть : ms, С запуска приложения : launch", current = { text = "Веб-часть", value = "ms" } },
      ],
      [for v in local.startup_variables : {
        type  = "custom", name = v.name, label = v.label, query = join(",", v.values)
        multi = true, includeAll = true, allValue = ".*", current = { text = "All", value = "$__all" }
      }],
      [for name, label in { version = "Версия", scenario = "Старт" } : {
        name                        = name, label = label, type = "textbox", query = ".*", current = { text = ".*", value = ".*" }
      }]
    ) }
    panels = concat(
      [for i, p in local.startup_panels : {
        id          = i + 1, title = p.title, type = "stat", datasource = local.loki_dashboard_ds
        gridPos     = { x = i * 4, y = 0, w = 4, h = 4 }
        description = "Успешные видимые переходы с выбранным таймером. p95 доступен от 20 замеров. Доля долгих загрузок считается среди этих переходов. Повторный запуск учитывается отдельно."
        fieldConfig = { defaults = { unit = p.unit, decimals = p.unit == "short" ? 0 : p.unit == "ms" ? 2 : 1, noValue = "—", color = { mode = "fixed", fixedColor = ["blue", "green", "orange", "yellow", "orange", "red"][i] } }, overrides = [] }
        options     = { textMode = "value", colorMode = "value", graphMode = "none", reduceOptions = { calcs = ["lastNotNull"], values = false } }
        targets     = [for name, expr in p.queries : { refId = "A", expr = expr, legendFormat = name, queryType = "instant", editorMode = "code" }]
      }],
      [{
        id            = 7, type = "timeseries", title = "Время по платформам · медиана за 15 минут", datasource = local.loki_dashboard_ds
        gridPos       = { x = 0, y = 4, w = 24, h = 8 }
        description   = "Каждая точка показывает медиану за предыдущие 15 минут. Пробел означает отсутствие измерений."
        maxDataPoints = 120
        fieldConfig   = { defaults = { unit = "ms", min = 0, color = { mode = "palette-classic" }, custom = { lineWidth = 2, fillOpacity = 7, showPoints = "auto", spanNulls = false } }, overrides = [] }
        options       = { legend = { displayMode = "list", placement = "bottom", showLegend = true }, tooltip = { mode = "multi" } }
        targets = [{ refId = "A", queryType = "range", editorMode = "code", legendFormat = "{{platform}}",
        expr = "quantile_over_time(0.5, ${local.startup_ok} | keep platform,${local.startup_clock} | unwrap ${local.startup_clock} | __error__=\"\" [15m]) by (platform)" }]
      }],
      [for i, p in local.startup_all_bars : {
        id          = 10 + i, title = p.title, type = "bargauge", datasource = local.loki_dashboard_ds
        gridPos     = { x = (i % 2) * 12, y = 12 + floor(i / 2) * 8, w = 12, h = 8 }
        fieldConfig = { defaults = { unit = p.unit, min = 0, noValue = "—", color = { mode = "continuous-blues" }, decimals = p.unit == "short" ? 0 : 2 }, overrides = [] }
        options     = { orientation = "horizontal", displayMode = "basic", showUnfilled = true, reduceOptions = { values = false, calcs = ["lastNotNull"] } }
        targets = [for j, v in p.q : {
          refId = substr("ABCDEFGHIJK", j, 1), expr = v.expr, legendFormat = v.name, editorMode = "code", queryType = "instant"
        }]
      }],
      [{
        id      = 50, type = "text", title = "Как читать отчёт", gridPos = { x = 0, y = 60, w = 24, h = 5 }
        options = { mode = "markdown", content = "**Страна** · edge — сеть, store — магазин, ZZ — неизвестна. **Начало отсчёта** · ms — навигация, launch — с запуска оболочки до первого экрана, включая выбор мира. Время старта оболочки и сети есть только при первом входе и восстановлении игры. Для переходов внутри игры выбирайте веб-часть.\n\n**События** · stall — предупреждение после 30 с. Оно возможно вместе с последующим успехом. exit — выход, error — прерванный переход. **Сеть** · для HTTP/3 смотрите общее соединение. Пустая панель означает, что замеров нет. Версия и старт принимают номер или `.*` для всех значений." }
      }]
    )
  }
}
