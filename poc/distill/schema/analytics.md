# Analytics Agent — Output Format

## `ce-search.sh "capacity factor" 1`

```json
{
  "query": "capacity factor",
  "results": [
    {
      "slug": "power-capacity-factor",
      "name": "Power Capacity Factor",
      "type": "Entity",
      "score": 1.617627515510029,
      "definition": "Power Capacity Factor is the ratio of the plant's actual generated energy to its maximum possible energy output over the same period, expressed as a percentage. It is calculated as the total energy output divided by the product of rated power and time period hours, multiplied by 100%.",
      "entityType": {
        "slug": "metric",
        "name": "Metric",
        "definition": "A named business measure that produces a single scalar value."
      },
      "properties": {
        "name": "Power Capacity Factor",
        "definition": "Power Capacity Factor is the ratio of the plant's actual generated energy to its maximum possible energy output over the same period, expressed as a percentage. It is calculated as the total energy output divided by the product of rated power and time period hours, multiplied by 100%.",
        "aliases": "capacity factor, power factor, plant capacity utilization, energy output ratio, capacity utilization, power generation ratio, plant power factor, capacity percentage, energy capacity factor, power output ratio",
        "domain": "solar-panel-monitoring-maintenance",
        "formula": "(ep.elec_perf_snapshot -> 'energy_yield' ->> 'specific_yield_kwh_kw')::real / (p.cap_mw * 1000 * hours_in_period)",
        "columns": "electrical_performance.elec_perf_snapshot",
        "tables": "electrical_performance, plants",
        "source": "distill",
        "tag_affected_systems": ["solar panel system"],
        "tag_environmental_factors": ["irradiance"],
        "tag_maintenance_category": "predictive"
      },
      "evidence": [
        {
          "slug": "ev-power-capacity-factor-compositeconceptsmd",
          "content": "Power Capacity Factor is the ratio of the plant's actual generated energy to its maximum possible energy output over the same period, expressed as a percentage. It is calculated as the total energy output divided by the product of rated power and time period hours, multiplied by 100%.\nFormula: (ep.elec_perf_snapshot -> 'energy_yield' ->> 'specific_yield_kwh_kw')::real / (p.cap_mw * 1000 * hours_in_period)\nColumns: electrical_performance.elec_perf_snapshot\nTables: electrical_performance, plants\nAliases: capacity factor, power factor, plant capacity utilization, energy output ratio, capacity utilization, power generation ratio, plant power factor, capacity percentage, energy capacity factor, power output ratio",
          "sourceFile": "benchmarks/external/bird-interact/kb/merged/composite_concepts.md",
          "documentSlug": "doc-benchmarks-external-bird-interact-kb-merged-compositeconceptsmd",
          "documentPath": "benchmarks/external/bird-interact/kb/merged/composite_concepts.md"
        }
      ],
      "related": [
        { "slug": "table-electricalperformance", "name": "electrical_performance", "edgeType": "belongsTo", "direction": "outgoing", "definition": "Database table: electrical_performance" },
        { "slug": "table-plants", "name": "plants", "edgeType": "belongsTo", "direction": "outgoing", "definition": "Database table: plants" },
        { "slug": "fill-factor-degradation", "name": "Fill Factor Degradation", "edgeType": "dependsOn", "direction": "outgoing", "definition": "Fill Factor Degradation measures the absolute difference between the initial fill factor and the current fill factor of a solar panel." },
        { "slug": "thermal-loss-factor", "name": "Thermal Loss Factor", "edgeType": "dependsOn", "direction": "outgoing", "definition": "Thermal Loss Factor measures the reduction in solar panel efficiency caused by cell temperature above a reference temperature." },
        { "slug": "annual-degradation-rate", "name": "Annual Degradation Rate", "edgeType": "dependsOn", "direction": "outgoing", "definition": "Annual Degradation Rate is the annualized rate of performance loss of a solar plant." },
        { "slug": "soiling-loss-index", "name": "Soiling Loss Index", "edgeType": "associatedWith", "direction": "outgoing", "definition": "Soiling Loss Index quantifies the percentage reduction in power output caused by dirt and debris accumulation." },
        { "slug": "effective-power-output", "name": "Effective Power Output", "edgeType": "dependsOn", "direction": "incoming", "definition": "Effective Power Output is the actual usable power from a solar system." },
        { "slug": "current-degradation-factor", "name": "Current Degradation Factor", "edgeType": "dependsOn", "direction": "incoming", "definition": "Current Degradation Factor quantifies the fractional loss of current-producing capability." }
      ]
    }
  ],
  "total": 1
}
```

## `ce-traverse.sh "power-capacity-factor" 1`

```json
{
  "root": "power-capacity-factor",
  "depth": 1,
  "nodes": [
    {
      "slug": "power-capacity-factor",
      "type": "Entity",
      "depth": 0,
      "properties": {
        "name": "Power Capacity Factor",
        "definition": "Power Capacity Factor is the ratio of the plant's actual generated energy to its maximum possible energy output over the same period, expressed as a percentage.",
        "formula": "(ep.elec_perf_snapshot -> 'energy_yield' ->> 'specific_yield_kwh_kw')::real / (p.cap_mw * 1000 * hours_in_period)",
        "columns": "electrical_performance.elec_perf_snapshot",
        "tables": "electrical_performance, plants",
        "domain": "solar-panel-monitoring-maintenance",
        "aliases": "capacity factor, power factor, plant capacity utilization, energy output ratio"
      }
    },
    {
      "slug": "table-electricalperformance",
      "type": "Entity",
      "depth": 1,
      "properties": { "name": "electrical_performance", "definition": "Database table: electrical_performance" }
    },
    {
      "slug": "table-plants",
      "type": "Entity",
      "depth": 1,
      "properties": { "name": "plants", "definition": "Database table: plants" }
    },
    {
      "slug": "thermal-loss-factor",
      "type": "Entity",
      "depth": 1,
      "properties": {
        "name": "Thermal Loss Factor",
        "definition": "Thermal Loss Factor measures the reduction in solar panel efficiency caused by cell temperature above a reference temperature (typically 25°C).",
        "formula": "((ec.env_snapshot -> 'temperatures' ->> 'cell_temp_c')::real - 25) * ABS(pm.tempcoeff)",
        "columns": "environmental_conditions.env_snapshot, panel_models.tempcoeff",
        "tables": "environmental_conditions, panel_models, plants"
      }
    },
    {
      "slug": "annual-degradation-rate",
      "type": "Entity",
      "depth": 1,
      "properties": {
        "name": "Annual Degradation Rate",
        "definition": "Annual Degradation Rate (ADR) is the annualized rate of performance loss of a solar plant.",
        "formula": "(ep.elec_perf_snapshot -> 'efficiency' ->> 'cumulative_deg_pct')::real / NULLIF(EXTRACT(YEAR FROM AGE(NOW(), p.goliveon)), 0)",
        "columns": "electrical_performance.elec_perf_snapshot, plants.goliveon",
        "tables": "electrical_performance, plants"
      }
    },
    {
      "slug": "metric",
      "type": "EntityType",
      "depth": 1,
      "properties": { "name": "Metric", "definition": "A named business measure that produces a single scalar value." }
    }
  ],
  "edges": [
    { "fromSlug": "power-capacity-factor", "toSlug": "table-electricalperformance", "type": "belongsTo", "properties": { "source": "distill-table-ensure" } },
    { "fromSlug": "power-capacity-factor", "toSlug": "table-plants", "type": "belongsTo", "properties": { "source": "distill-table-ensure" } },
    { "fromSlug": "power-capacity-factor", "toSlug": "thermal-loss-factor", "type": "dependsOn", "properties": { "reason": "Thermal losses reduce panel efficiency and thus overall system output.", "source": "distill-ontologist" } },
    { "fromSlug": "power-capacity-factor", "toSlug": "annual-degradation-rate", "type": "dependsOn", "properties": { "reason": "Capacity factor decreases over time due to annual degradation.", "source": "distill-ontologist" } },
    { "fromSlug": "power-capacity-factor", "toSlug": "soiling-loss-index", "type": "associatedWith", "properties": { "reason": "Soiling directly impacts energy output used in capacity factor calculations.", "source": "distill-ontologist" } },
    { "fromSlug": "power-capacity-factor", "toSlug": "metric", "type": "isA" }
  ]
}
```

## Entity types

| Type | Description |
|------|-------------|
| Metric | KPIs, ratios, scores, rates, aggregations — answers a business question |
| Column | A specific database column with table.column reference |
| Table | A database table/view with grain, primary key, temporal key |
| Condition | Named filter, classification rule, or data scoping pattern |
| Formula | Reusable SQL expression (CTE, CASE, type-cast, JSON access) |
| JoinPath | Join condition between two tables with ON clause and WHERE filters |
| Term | Domain jargon, abbreviation, or colloquial phrase mapping to a technical entity |
| EnumValue | Specific valid value for a coded/enumerated column |
| DataSource | Database, schema, catalog, or connection target |

## Edge types

| Edge | From | To | Meaning |
|------|------|----|---------|
| usesColumn | Metric, Condition, Formula | Column | References or reads from this column |
| computedVia | Metric | Formula | Calculated using this formula |
| filteredBy | Metric, Condition | Column, EnumValue | Applies a filter or uses a specific value |
| belongsTo | Column | Table | This column belongs to this table |
| connectsTable | JoinPath | Table | Join path connects these tables |
| aliasOf | Term | Metric, Condition, Column, EnumValue | Informal name or synonym |
| dependsOn | Metric, Formula | Metric, Column | Requires as input |
| hasValue | Column | EnumValue | Accepts this enumerated value |
| hostedIn | Table | DataSource | Lives in this database/schema |
| associatedWith | any | any | Meaningfully related, no more specific type |

## Properties per entity

| Property | Type | HintField | Description |
|----------|------|-----------|-------------|
| name | string | | Short canonical label |
| definition | string | | Fact-dense summary |
| aliases | string[] | | Search phrases, synonyms, abbreviations |
| domain | string | | Domain slug |
| formula | string | yes | Verbatim SQL expression or calculation |
| columns | string[] | yes | Exact table.column references |
| tables | string[] | yes | All tables involved |
| filters | string[] | yes | Verbatim SQL WHERE conditions |
| thresholds | string[] | yes | Numeric or categorical cutoffs |
| tags | object | | Brief-generated metadata (tag_*) |
