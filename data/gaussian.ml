let square x = x * x in
let gaussian x =
  if x = 0 then 399
  else if x = 1 then 242
  else if x = 2 then 54
  else if x = 3 then 4
  else 0
in
let rec gaussian_sum n =
  if n <= 0 then gaussian 0
  else gaussian n + gaussian_sum (n - 1)
in
let result = gaussian_sum 5 in
result
