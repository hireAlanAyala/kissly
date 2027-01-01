// expect: 10: error[E0277]: a row's field cannot be `u64`
// A row's field is one of the SDK's cell types.
use kissly::__sdk_glue::{self as glue, Cells, ReadError};

pub struct Row {
    pub count: u64,
}

pub fn row(c: &mut Cells) -> Result<Row, ReadError> {
    Ok(Row { count: glue::cell(c, "count")? })
}
