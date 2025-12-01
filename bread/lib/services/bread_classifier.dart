import 'dart:io';
import 'dart:typed_data';
import 'dart:math' as math;
import 'package:flutter/services.dart';
import 'package:tflite_flutter/tflite_flutter.dart';
import 'package:image/image.dart' as img;

class BreadClassifier {
  Interpreter? _interpreter;
  List<String> _labels = [];
  bool _isLoaded = false;
  
  // ============================================
  // PREPROCESSING CONFIGURATION
  // ============================================
  // If accuracy is low, try these settings:
  //
  // Option 1: ImageNet Normalization (most common)
  //   useImageNetNormalization = true
  //   useBGR = false
  //   useCenterCrop = true
  //
  // Option 2: BGR Color Order
  //   useImageNetNormalization = false
  //   useBGR = true
  //   useCenterCrop = true
  //
  // Option 3: No Center Crop (if bread fills entire image)
  //   useImageNetNormalization = false
  //   useBGR = false
  //   useCenterCrop = false
  //
  // Option 4: ImageNet + BGR (some models use both)
  //   useImageNetNormalization = true
  //   useBGR = true
  //   useCenterCrop = true
  // ============================================
  
  // Try simple normalization first (most common for custom-trained models)
  // If this doesn't work, try the other options below
  bool useImageNetNormalization = false;  // Try false first for custom models
  bool useBGR = false;
  bool useCenterCrop = false;  // Try false - don't crop, just resize (preserves full image)

  bool get isLoaded => _isLoaded;

  Future<void> loadModel() async {
    try {
      // Load labels
      final labelData = await rootBundle.loadString('assets/labels.txt');
      _labels = labelData.split('\n').map((label) => label.trim()).toList();
      _labels.removeWhere((label) => label.isEmpty);

      // Load model
      final interpreterOptions = InterpreterOptions();
      _interpreter = await Interpreter.fromAsset(
        'assets/model_unquant.tflite',
        options: interpreterOptions,
      );

      _isLoaded = true;
    } catch (e) {
      print('Error loading model: $e');
      _isLoaded = false;
    }
  }

  Future<Map<String, dynamic>?> classifyImage(File imageFile) async {
    if (!_isLoaded || _interpreter == null) {
      print('Model not loaded - isLoaded: $_isLoaded, interpreter: ${_interpreter != null}');
      return null;
    }

    try {
      print('Starting image classification...');
      
      // Read and preprocess image
      final imageBytes = await imageFile.readAsBytes();
      print('Image bytes read: ${imageBytes.length}');
      
      final image = img.decodeImage(imageBytes);
      
      if (image == null) {
        print('Failed to decode image');
        return null;
      }
      
      print('Image decoded: ${image.width}x${image.height}');

      // Get model input shape
      final inputTensor = _interpreter!.getInputTensor(0);
      final inputShape = inputTensor.shape;
      print('Model input shape: $inputShape');
      print('Input tensor type: ${inputTensor.type}');
      
      final inputHeight = inputShape.length > 1 ? inputShape[1] : 224;
      final inputWidth = inputShape.length > 2 ? inputShape[2] : 224;
      
      print('Resizing to: ${inputWidth}x${inputHeight}');
      
      // Resize image with better interpolation
      img.Image processedImage = image;
      
      // Center crop to square if enabled (some models work better with square inputs)
      if (useCenterCrop && image.width != image.height) {
        final size = image.width < image.height ? image.width : image.height;
        final offsetX = (image.width - size) ~/ 2;
        final offsetY = (image.height - size) ~/ 2;
        processedImage = img.copyCrop(image, 
          x: offsetX, 
          y: offsetY, 
          width: size, 
          height: size
        );
        print('Center cropped to: ${processedImage.width}x${processedImage.height}');
      }
      
      // Resize with linear interpolation for better quality
      final resizedImage = img.copyResize(
        processedImage, 
        width: inputWidth, 
        height: inputHeight,
        interpolation: img.Interpolation.linear,
      );
      print('Resized image: ${resizedImage.width}x${resizedImage.height}');
      
      // Convert to Float32List - tflite_flutter prefers typed data
      final inputBuffer = Float32List(inputHeight * inputWidth * 3);
      
      // ImageNet normalization constants (common for many models)
      const meanR = 0.485;
      const meanG = 0.456;
      const meanB = 0.406;
      const stdR = 0.229;
      const stdG = 0.224;
      const stdB = 0.225;
      
      // Fill input buffer with normalized pixel values
      int bufferIndex = 0;
      for (int y = 0; y < inputHeight; y++) {
        for (int x = 0; x < inputWidth; x++) {
          final pixel = resizedImage.getPixel(x, y);
          
          double r, g, b;
          
          if (useImageNetNormalization) {
            // ImageNet normalization: (pixel/255 - mean) / std
            r = (pixel.r / 255.0 - meanR) / stdR;
            g = (pixel.g / 255.0 - meanG) / stdG;
            b = (pixel.b / 255.0 - meanB) / stdB;
          } else {
            // Simple normalization [0, 1]
            r = pixel.r / 255.0;
            g = pixel.g / 255.0;
            b = pixel.b / 255.0;
          }
          
          // Apply channel order (RGB or BGR)
          if (useBGR) {
            inputBuffer[bufferIndex++] = b;
            inputBuffer[bufferIndex++] = g;
            inputBuffer[bufferIndex++] = r;
          } else {
            inputBuffer[bufferIndex++] = r;
            inputBuffer[bufferIndex++] = g;
            inputBuffer[bufferIndex++] = b;
          }
        }
      }
      
      print('Input buffer created: ${inputBuffer.length} elements');

      // Get output shape
      final outputTensor = _interpreter!.getOutputTensor(0);
      final outputShape = outputTensor.shape;
      print('Model output shape: $outputShape');
      print('Output tensor type: ${outputTensor.type}');
      
      // Create output in the exact shape the model expects [1, 10]
      // The output must match the tensor shape exactly
      final output = List.generate(outputShape[0] ?? 1, (_) {
        return List.filled(outputShape.length > 1 ? outputShape[1] : _labels.length, 0.0);
      });
      
      print('Output created with shape: [${output.length}, ${output[0].length}]');

      print('Running inference...');
      
      // Create input in nested format [1, height, width, 3]
      final inputNested = List.generate(1, (_) {
        return List.generate(inputHeight, (y) {
          return List.generate(inputWidth, (x) {
            final idx = (y * inputWidth + x) * 3;
            return [
              inputBuffer[idx],
              inputBuffer[idx + 1],
              inputBuffer[idx + 2],
            ];
          });
        });
      });
      
      // Run inference with properly shaped input and output
      _interpreter!.run(inputNested, output);
      print('Inference completed');

      // Extract results from nested output [1, 10] -> [10]
      final results = output[0];
      
      print('Raw output values: ${results.take(3).toList()}...');
      
      // Check if output needs softmax
      // Logits typically have large positive/negative values and don't sum to ~1
      // Probabilities are in [0,1] and typically sum close to 1
      final sum = results.fold(0.0, (a, b) => a + b);
      final hasLargeValues = results.any((v) => v.abs() > 10.0);
      final isInRange = results.every((v) => v >= 0.0 && v <= 1.0);
      
      List<double> processedResults = results;
      
      // Apply softmax if values look like logits (large values or don't sum to ~1)
      if (hasLargeValues || (!isInRange && (sum < 0.5 || sum > 1.5))) {
        print('Applying softmax (detected logits)');
        // Apply softmax for numerical stability
        double maxLogit = results.reduce((a, b) => a > b ? a : b);
        double sumExp = 0.0;
        for (int i = 0; i < results.length; i++) {
          sumExp += math.exp(results[i] - maxLogit);
        }
        processedResults = results.map((logit) => 
          (math.exp(logit - maxLogit) / sumExp)
        ).toList();
        print('After softmax, sum: ${processedResults.fold(0.0, (a, b) => a + b)}');
      } else {
        print('Using raw output (already probabilities)');
        // Ensure values are in [0,1] range
        processedResults = results.map((v) => v.clamp(0.0, 1.0)).toList();
      }
      
      // Find top prediction and log all predictions for debugging
      double maxScore = 0.0;
      int maxIndex = 0;
      final predictions = <MapEntry<int, double>>[];
      
      for (int i = 0; i < processedResults.length; i++) {
        predictions.add(MapEntry(i, processedResults[i]));
        if (processedResults[i] > maxScore) {
          maxScore = processedResults[i];
          maxIndex = i;
        }
      }
      
      // Sort predictions for logging
      predictions.sort((a, b) => b.value.compareTo(a.value));
      
      // Log top 3 predictions for debugging
      print('Top 3 predictions:');
      for (int i = 0; i < predictions.length && i < 3; i++) {
        final idx = predictions[i].key;
        final conf = predictions[i].value * 100;
        final labelName = _labels[idx].contains(' ') 
            ? _labels[idx].split(' ').sublist(1).join(' ')
            : _labels[idx];
        print('  ${i + 1}. $labelName: ${conf.toStringAsFixed(2)}%');
      }

      // Get label (remove index prefix if present)
      String label = _labels[maxIndex];
      if (label.contains(' ')) {
        final parts = label.split(' ');
        label = parts.sublist(1).join(' ');
      }

      // Calculate confidence percentage
      final confidence = (maxScore * 100).clamp(0.0, 100.0);
      
      print('Final prediction: $label with ${confidence.toStringAsFixed(2)}% confidence');

      return {
        'label': label,
        'confidence': confidence,
        'allPredictions': processedResults.asMap().entries.map((e) => {
          'label': _labels[e.key].contains(' ') 
              ? _labels[e.key].split(' ').sublist(1).join(' ')
              : _labels[e.key],
          'confidence': (e.value * 100).clamp(0.0, 100.0),
        }).toList()
          ..sort((a, b) => (b['confidence'] as double).compareTo(a['confidence'] as double)),
      };
    } catch (e, stackTrace) {
      print('Error classifying image: $e');
      print('Error type: ${e.runtimeType}');
      print('Stack trace: $stackTrace');
      return null;
    }
  }

  void dispose() {
    _interpreter?.close();
    _interpreter = null;
    _isLoaded = false;
  }
}



