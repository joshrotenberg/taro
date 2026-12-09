;; Count points of a size x size grid that stay inside the Mandelbrot set: float math in nested loops.
(fn mandel [size max-iter]
  (var count 0)
  (for [y 0 (- size 1)]
    (local ci (- (/ (* 2.0 y) size) 1.0))
    (for [x 0 (- size 1)]
      (local cr (- (/ (* 2.5 x) size) 2.0))
      (var zr 0.0)
      (var zi 0.0)
      (var i 0)
      (var inside true)
      (while (and inside (< i max-iter))
        (local zr2 (* zr zr))
        (local zi2 (* zi zi))
        (if (> (+ zr2 zi2) 4.0)
            (set inside false)
            (do
              (set zi (+ (* 2.0 zr zi) ci))
              (set zr (+ (- zr2 zi2) cr))
              (set i (+ i 1)))))
      (when inside
        (set count (+ count 1)))))
  count)

(print (string.format "mandel(1000, 100) = %d" (mandel 1000 100)))
