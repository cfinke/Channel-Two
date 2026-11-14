from kivy.app import App
from kivy.uix.widget import Widget
import kivy.uix.button as kb

from vncdotool import api

class ChannelTwoChanger(Widget):
    pass

class ChannelTwoChangerApp(App):
    def build(self):
        return ChannelTwoChanger()

if __name__ == '__main__':
    ChannelTwoChangerApp().run()