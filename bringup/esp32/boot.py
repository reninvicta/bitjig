# Runs first at every power-up: put every control pin in its safe state.
from machine import Pin
Pin(45, Pin.OUT, value=0)   # FPGA_PWR_EN: FPGA rails off
Pin(46, Pin.OUT, value=0)   # USB_SEL: USB stays with the ESP32
Pin(21, Pin.OUT, value=1)   # LCD_nBL: backlight off
