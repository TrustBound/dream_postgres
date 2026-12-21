//// A matcher that gives the client reason of a chunk that the COPY did not take.

import dream_postgres/error.{type Reason}
import dream_postgres/internal/driver/connection/request_failure.{
  type ChunkError,
}
import dream_postgres/internal/query/driver_executor.{create_chunk_error_reason}
import dream_test/types.{type MatchResult, MatchFailed, MatchOk}

/// Give the client reason of a chunk that the COPY did not take, as the client sees it.
///
/// ## Example
///
/// ```gleam
/// connection_request_failure.ChunkCopyNotRunning
/// |> should
/// |> map_chunk_error()
/// |> be_equal(error.CopyNotRunning)
/// |> or_fail_with("Expected CopyNotRunning")
/// ```
pub fn map_chunk_error(
  result: MatchResult(ChunkError(String)),
) -> MatchResult(Reason) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(chunk_error) -> MatchOk(create_chunk_error_reason(chunk_error))
  }
}
