let x = ccall float_of_int 1 2 in
let y = ccall float_of_int 1 3 in
let z = ccall pow 2 x y in
ccall int_of_float 1 z
