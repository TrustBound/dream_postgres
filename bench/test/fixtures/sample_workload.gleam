//// A workload with every kind of step, value, type and source, for the
//// round trip of the workload file.

import bench/parameter_type.{
  ArrayType, BooleanType, DateType, DoublePrecisionType, EnumType, InetType,
  IntegerType, JsonbType, TextType, TimeType, TimestampWithTimeZoneType,
  UuidType,
}
import bench/workload.{
  type Workload, ArrayValue, BooleanValue, BytesValue, DateValue, DescribeFailed,
  ExpectFailure, ExpectRows, FloatValue, Generated, Header, IntegerValue,
  NullValue, Parameter, Recorded, ResetStep, Reused, RunStep, Session,
  SkippedStep, StatementNotDescribed, StatementRefused, TextValue, TimeValue,
  TimestampValue, UnsupportedType, Workload, format_version,
}

/// The seed in the header of the sample workload.
pub const sample_seed = 831

/// The sample workload: two sessions.
pub fn sample_workload() -> Workload {
  Workload(
    header: Header(
      format_version:,
      method: "generated",
      seed: sample_seed,
      fixture_directory: "test/fixtures/db",
    ),
    sessions: [
      Session("first.json", [
        ResetStep("TRUNCATE TABLE users"),
        RunStep(
          "INSERT INTO users (id, active, score, rank) VALUES ($1, $2, $3, $4)",
          [
            Parameter(
              UuidType,
              BytesValue(<<
                1,
                2,
                3,
                4,
                5,
                6,
                7,
                8,
                9,
                10,
                11,
                12,
                13,
                14,
                15,
                16,
              >>),
              Generated,
            ),
            Parameter(BooleanType, BooleanValue(True), Generated),
            Parameter(DoublePrecisionType, FloatValue(12.5), Recorded),
            Parameter(IntegerType, IntegerValue(-7), Reused(0, 1, 2)),
          ],
          ExpectRows(1),
        ),
        RunStep(
          "SELECT $1, $2, $3, $4, $5, $6, $7",
          [
            Parameter(TextType, TextValue("line \"one\"\nline two"), Generated),
            Parameter(JsonbType, TextValue("{\"bench\":1}"), Generated),
            Parameter(DateType, DateValue(20_089), Generated),
            Parameter(TimeType, TimeValue(3_723_000_004), Generated),
            Parameter(
              TimestampWithTimeZoneType,
              TimestampValue(1_735_689_600_000_001),
              Generated,
            ),
            Parameter(InetType, NullValue, Generated),
            Parameter(
              ArrayType(EnumType("role", "owner", ["member"])),
              ArrayValue([TextValue("owner"), NullValue, TextValue("member")]),
              Generated,
            ),
          ],
          ExpectFailure,
        ),
      ]),
      Session("second.json", [
        SkippedStep("SELECT embedding", UnsupportedType("public.vector")),
        SkippedStep("SELECT nothing", StatementRefused("42P01", "no table")),
        SkippedStep("SELECT later", DescribeFailed("RunFailed")),
        SkippedStep("SELECT unseen", StatementNotDescribed),
      ]),
    ],
  )
}
