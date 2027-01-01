# Graph rendering in Purlory

Use the original [3b1b/manim](https://github.com/3b1b/manim) as the reference for mathematical presentation. Consult the implementation when a new view, coordinate system or rendering choice is unclear. The app remains native and offline. Manim is a design reference and is not executed by Purlory.

| Question | Manim reference | Purlory implementation |
| --- | --- | --- |
| Where does a point land? | [CoordinateSystem, Axes, ThreeDAxes](https://github.com/3b1b/manim/blob/master/manimlib/mobject/coordinate_systems.py) | Keep mathematical coordinates in the document engine. MathPlotTransform maps a viewport to top-left coordinates. Flip once at the Core Graphics boundary. |
| How does the curve advance? | [ParametricCurve](https://github.com/3b1b/manim/blob/master/manimlib/mobject/functions.py) | Evaluate both components at the same increasing parameter. Split invalid intervals. A polar radius is signed, and an Argand plot uses the real and imaginary components. Preserve equal units for geometric views. |
| Where do camera and lighting belong? | [ParametricSurface](https://github.com/3b1b/manim/blob/master/manimlib/mobject/types/surface.py) | Build bounded faces from an explicit height function. Apply the saved view transform, reject undefined cells and project the visible geometry before drawing. Share face shading with publication. |
| How should vectors and deformations read? | [Vector fields](https://github.com/3b1b/manim/blob/master/manimlib/mobject/vector_field.py) and [linear transformations](https://github.com/3b1b/manim/blob/master/manimlib/animation/transform.py) | Preserve the original axes, transform the grid and basis, and distinguish arrow length on screen from the actual vector magnitude. |

## Engineering conventions

Keep numerical operations independent of window dimensions except for bounded tessellation and visual error. The same saved options flow into the live worker and MathPlotRasterizer. Reject unrecognized headers and preserve source on failure. Do not smooth over a gap or connect the first and last sample automatically. Display approximations with their limitations.

For Cartesian analysis, derivative and signed integration target the first row. Intersections compare function pairs. Log axes require strictly positive bounds and use base 10. Switch to linear axes for analysis. Embedded data starts with csv, optionally followed by x,y, with one finite numeric pair per line. It contains no file paths or executable formulas.

For a new mode, verify a known numerical result, invalid inputs, cancellation and bounded work. Then compare a live view, a saved view reopened from source, and an exported figure. Include unequal viewport dimensions and an appearance change. Preserve IME, selection and undo when manipulating a view.
