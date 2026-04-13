let rec fill_range arr idx size =
  if idx >= size then arr
  else
    let _ = ccall array_set 3 arr idx idx in
    fill_range arr (idx + 1) size
in
let arr = ccall make_array 2 3 (ccall float_of_int 1 0) in
let _ = fill_range arr 0 3 in
ccall int_of_float 1 (ccall array_get 2 arr 1)
